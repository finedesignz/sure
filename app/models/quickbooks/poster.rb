# Sends what QuickBooks does not have yet, each line once.
#
# A line whose money is already there in another form (see Quickbooks::Booked)
# is held back. The posting that carries it no longer matches Sure and is
# reported as changed, for the user to correct in QuickBooks.
class Quickbooks::Poster
  # How often a long run looks for a cancellation.
  CANCEL_CHECK_EVERY = 25

  attr_reader :stats

  def initialize(connection, cancelled: -> { false })
    @connection = connection
    @cancelled = cancelled
    @stats = { posted: 0, failed: 0, blocked: 0 }
  end

  # Raises Provider::QuickbooksOnline::Error when QuickBooks stops answering;
  # what is unsent or unanswered then goes out with the next run.
  def post
    settle_unanswered
    mark_changed
    drop_obsolete_failures

    lines.each_with_index do |line, index|
      break if (index % CANCEL_CHECK_EVERY).zero? && cancelled.call
      next if postings[line.entry.id]&.posted?

      carrying = booked.carrying(line)
      if carrying.empty?
        send_line(line)
      elsif (posting = booked.returned(line, carrying))
        take_over(posting, line)
      elsif carrying.none? { |posted| posted.same_as?(line) }
        stats[:blocked] += 1
      end
    end

    stats.merge(ledger.waiting)
  end

  private
    attr_reader :connection, :cancelled

    def ledger
      @ledger ||= Quickbooks::Ledger.new(connection)
    end

    delegate :lines, to: :ledger

    def chart
      @chart ||= Quickbooks::Chart.new(connection, lines: lines)
    end

    def postings
      @postings ||= connection.postings.index_by(&:entry_id)
    end

    # Requests sent without an answer come first. QuickBooks may have made the
    # transaction: look for it, and only then send the same request again, which
    # QuickBooks answers with the first result if it still knows it.
    def settle_unanswered
      postings.values.select(&:sending?).each do |posting|
        marker = Quickbooks::Payload.marker(posting.request_id)
        made = connection.with_access_token do |token|
          connection.provider.find_transaction(token, connection.realm_id, posting.resource, date: posting.date, marker: marker)
        end
        made ? settle(posting, made) : deliver(posting)
      end
    end

    def send_line(line)
      # A refused request made nothing, so what replaces it is a new one.
      request_id = SecureRandom.uuid
      resource, payload = Quickbooks::Payload.build(line, chart, request_id: request_id, currency: transaction_currency)
      posting = posting_for(line)
      posting.update!(status: :sending, request_id: request_id, resource: resource, payload: payload, error: nil)
      deliver(posting)
    rescue Provider::QuickbooksOnline::Error => e
      # An account could not be made for this line; nothing was sent for it.
      raise unless e.rejected?
      posting_for(line).update!(status: :failed, request_id: request_id, resource: "Account", payload: {}, error: e.message)
      stats[:failed] += 1
    end

    # The line's posting, new or refused before, as it stands now.
    def posting_for(line)
      posting = postings[line.entry.id] ||= connection.postings.new
      posting.assign_attributes(snapshot(line))
      posting
    end

    def snapshot(line)
      {
        entry_id: line.entry.id, account_id: line.entry.account_id, legs: line.legs, kind: line.kind, digest: line.digest,
        description: line.entry.name, date: line.date, amount: line.entry.amount
      }
    end

    # The entry was deleted and came back under a new id, so its posting moves
    # over to it.
    def take_over(posting, line)
      postings.delete(posting.entry_id)
      former_legs = posting.legs
      posting.update!(changed_at: nil, current_digest: nil, corrected_digest: nil, **snapshot(line))
      postings[line.entry.id] = posting
      booked.move(posting, from: former_legs)
    end

    def deliver(posting)
      posting.increment!(:attempts)
      remote = connection.with_access_token do |token|
        connection.provider.create(token, connection.realm_id, posting.resource, posting.payload, request_id: posting.request_id)
      end
      settle(posting, remote)
    rescue Provider::QuickbooksOnline::Error => e
      raise unless e.rejected?
      posting.update!(status: :failed, error: e.message)
      stats[:failed] += 1
    end

    def settle(posting, remote)
      posting.update!(status: :posted, remote_id: remote["Id"], posted_at: Time.current, error: nil)
      @booked&.add(posting, just_sent: true)
      stats[:posted] += 1
    end

    def booked
      @booked ||= Quickbooks::Booked.new(postings.values)
    end

    # What was sent is never edited, so tell the user where Sure moved on. An
    # entry merely outside what is sent now, by account or first day, is fine.
    def mark_changed
      by_entry = lines.each_with_object({}) { |line, index| line.legs.each { |leg| index[leg["entry_id"]] = line } }
      out_of_scope = Entry.where(id: postings.keys)
        .where("account_id NOT IN (?) OR date < ?", connection.sent_accounts.select(:id), connection.start_on).pluck(:id).to_set

      postings.each_value do |posting|
        next if !posting.posted? || out_of_scope.include?(posting.entry_id)

        line = by_entry[posting.entry_id]
        posting.compare!(
          if line.nil? then QuickbooksPosting::GONE
          elsif line.entry.id == posting.entry_id then line.digest
          else posting.same_as?(line) ? posting.digest : QuickbooksPosting::GONE
          end
        )
      end
    end

    # A refused entry since excluded, deleted or held back has nothing to retry.
    def drop_obsolete_failures
      current = lines.to_set { |line| line.entry.id }
      postings.delete_if { |entry_id, posting| posting.failed? && !current.include?(entry_id) && posting.destroy! }
    end

    # QuickBooks wants the currency named once a company uses several.
    def transaction_currency
      connection.multicurrency? ? connection.family.currency : nil
    end
end
