# Decides what to ask QuickBooks next in one Web Connector session, and what its
# answer means for the posting at hand.
#
# A session first makes sure the right company is open. Then, for each posting,
# it looks up or adds the accounts it needs and sends it on its own. Only one
# posting is ever without an answer: until QuickBooks has settled it, the
# connection sends nothing newer.
#
# What stands in the way of an account is noted on its mapping. The planner then
# holds back the transactions that need it until the account is checked again.
class QuickbooksItem::Desktop::Conversation
  FINISHED = 100
  FAILED = -1
  # Keeps a session short. The Web Connector comes back for the rest.
  POSTINGS_PER_SESSION = 100
  # Looking an account up, adding up to five levels and looking again. More means
  # that QuickBooks says it has the account, yet never finds it by its name.
  ACCOUNT_REQUESTS_PER_MAPPING = 10
  # For trouble with an account that may be over by then.
  RECHECK_AFTER = 1.hour
  # QuickBooks could not read the request, so it did nothing with it.
  UNREADABLE = "80040400".freeze

  # Ends the session. The message is for the member.
  class Stop < StandardError
    attr_reader :logged

    def initialize(message, logged: false)
      super(message)
      @logged = logged
    end
  end

  class << self
    # Call at the start of a run, before anything is counted.
    def prepare(item)
      item.outbox.release_unsent!
      item.recheck_accounts!
    end

    # A connection that has not met its company yet gets a session as well, so the
    # member sees that it works before switching on sending.
    def needed?(item)
      item.company_key.nil? || waiting_count(item).positive?
    end

    def waiting_count(item)
      return 0 if !item.sending? || awaiting_answer?(item)

      due = item.postings.due.where(attempts: ...QuickbooksItem::Outbox::MAX_ATTEMPTS).count
      [ due + item.planner.ready_count, POSTINGS_PER_SESSION ].min
    end

    # An unanswered posting whose time to be repeated has not come. One that won't
    # be, because its account is no longer sent, keeps nothing waiting.
    def awaiting_answer?(item)
      item.postings.unanswered.where(attempts: ...QuickbooksItem::Outbox::MAX_ATTEMPTS)
        .where("next_attempt_at > ?", Time.current)
        .where("error_code IS NULL OR error_code NOT IN (?)", [ QuickbooksItem::Outbox::PARKED, QuickbooksItem::Outbox::REPEAT_REFUSED ])
        .any? { |posting| item.sends?(posting) }
    end
  end

  def initialize(session)
    @session = session
    @item = session.quickbooks_item
  end

  # @return [String] qbXML, or "" when the session is over
  def next_request(host_answer:, company_file:, qbxml_version:)
    return "" if session.last_error
    stop(:no_answer) if session.step
    stop(:company_changed) if state["company"] && company_file.present? && company_file != state["company_file"]

    unless state["company"]
      stop(:too_old) if qbxml_version < QuickbooksItem::Desktop::Qbxml::VERSION
      state["company_file"] = company_file
      return ask("company", qbxml.company_query) unless meet_company(host_answer)
    end
    return ask("currency", qbxml.currency_query(home_currency_name)) if home_currency_name && !state["currency_known"]

    # A session can't end on a request, so with nothing left it asks for nothing much.
    posting_request || ask("idle", qbxml.host_query)
  rescue Stop => error
    fail_with(error)
    ""
  end

  # @return [Integer] progress in percent, FINISHED or FAILED
  def receive(response, hresult:, message:)
    return FAILED if session.last_error

    step = session.step
    stop(:unexpected_answer) unless step
    posting = session.posting
    session.update!(step: nil, posting: (posting unless step == "posting"))

    failure = [ hresult, message ].compact_blank.join(": ").presence
    if failure || response.blank?
      receive_failure(step, posting, code: hresult.presence || "no_answer", message: failure || problem(:no_answer))
    else
      receive_answer(step, posting, response)
    end

    finished_after?(step) ? FINISHED : progress
  rescue Stop => error
    fail_with(error)
    FAILED
  end

  private
    attr_reader :session, :item

    def state
      session.state
    end

    def outbox
      item.outbox
    end

    def qbxml
      QuickbooksItem::Desktop::Qbxml
    end

    def home_currency_name
      state.dig("company", "home_currency_name")
    end

    # --- Company ---

    # Checks the open company against the connection, or ties a new connection to it.
    #
    # @return [Boolean] false when the answer doesn't tell enough
    def meet_company(xml, last_chance: false)
      company = read_company(xml)
      stop(:unknown_company) if company.nil? && last_chance
      return false unless company

      open = { name: company.name, path: state["company_file"], stamps: company.stamps }
      # The stamp decides in some cases, and the Web Connector may have left it out.
      return false if company.stamps.empty? && !last_chance && !item.same_company?(**open)

      known = item.meet_company(**open) or refuse_company(open)
      # The session goes along when an earlier connection takes over.
      @item = session.quickbooks_item = known

      # A single currency goes unnamed. The page has the member check it.
      item.update!(home_currency: item.currency) if company.home_currency_name.nil? && item.home_currency.nil?
      state["company"] = { "closing_date" => company.closing_date&.iso8601, "home_currency_name" => company.home_currency_name }
      session.save!
      true
    end

    def refuse_company(open)
      stop(:no_company_file) if open[:path].blank?
      stop(:company_taken, name: open[:name]) if item.company_key.nil?
      stop(:wrong_company, name: open[:name], path: open[:path], expected: item.name, expected_path: item.company_file)
    end

    def read_company(xml)
      QuickbooksItem::Desktop::Answer.new(xml).company if xml.present?
    rescue QuickbooksItem::Desktop::SafeXml::Invalid
      nil
    rescue QuickbooksItem::Desktop::Answer::UnreadableClosingDate => error
      stop(:unreadable_closing_date, date: error.message.truncate(40))
    end

    # QuickBooks names its home currency in words; Sure needs the code.
    def receive_currency(answer)
      code = answer.result("CurrencyQuery")&.records("Currency")&.first&.at_xpath("./CurrencyCode")&.text
      stop(:unknown_currency, currency: home_currency_name) if code.blank?

      item.update!(home_currency: code.upcase, home_currency_from_company: true)
      state["currency_known"] = true
      session.save!
    end

    # --- Postings ---

    def posting_request
      while item.sending? && (posting = session.posting || pick_posting)
        request = request_for(posting)
        return request if request
      end
    end

    def pick_posting
      return if !item.sending? || session.postings_count >= POSTINGS_PER_SESSION || self.class.awaiting_answer?(item)

      posting = outbox.next_postings(limit: 1).first
      session.update!(posting: posting, postings_count: session.postings_count + 1) if posting
      posting
    end

    # @return [String, nil] nil when the posting was turned down here
    def request_for(posting)
      # QuickBooks may hold it already, so nothing but its answer may settle it.
      return repeat(posting) if posting.handed_over?
      return turn_down(posting, "closing_date", problem(:closing_date, date: I18n.l(closing_date, format: :long))) if closing_date && posting.date <= closing_date

      account, counter = posting.account_mapping, posting.counter_mapping
      request = account_request(posting, [ account, counter ].reject(&:remote_id))
      return request if request || session.posting.nil?
      # One was renamed just now, so start over with its new name.
      return request_for(posting) unless account.remote_id && counter.remote_id
      # QuickBooks takes a transfer from an account to itself, which moves nothing.
      return hold_back(posting, counter, problem(:same_account, name: counter.remote_name)) if account.remote_id == counter.remote_id

      transmit(posting, account, counter)
    rescue QuickbooksItem::Desktop::Accounts::Unusable => error
      hold_back(posting, error.mapping, error.message)
    end

    def transmit(posting, account, counter)
      body = outbox.attempt!(posting, qbxml.posting(posting, account: account, counter: counter, answered_request_id: item.answered_request_id))
      item.update!(answered_request_id: nil)
      ask("posting", body, first_time: true)
    rescue ActiveRecord::RecordNotFound
      # The claim was released in the meantime, or the member no longer sends it.
      session.update!(posting: nil)
      outbox.release_unsent!
      nil
    end

    # QuickBooks repeats its answer to a request it remembers, but only the company
    # file itself tells for sure. So look there first, which counts as an attempt.
    def repeat(posting)
      if state["absent"] == posting.id
        return ask("posting", posting.request_body) if outbox.may_repeat?(posting, alike: state["alike"])

        session.update!(posting: nil)
        return
      end

      # A search spans several requests, and counts as one attempt.
      search = state["search"]
      unless search && search["posting"] == posting.id
        outbox.attempt!(posting, posting.request_body)
        search = state["search"] = { "posting" => posting.id }
      end
      ask("lookup", qbxml.posting_query(posting, changed: search["changed"].present?, iterator_id: search["page"]))
    rescue ActiveRecord::RecordNotFound
      # Settled by the member in the meantime.
      session.update!(posting: nil)
      nil
    end

    def receive_lookup(posting, answer)
      type = qbxml.type_in(posting.request_body)
      result = answer.result("#{type}Query")

      # Status 1 says that nothing matched.
      if result.nil? || !result.about?(posting) || !(result.ok? || result.code == "1")
        postpone(posting, *(result ? [ result.code, result.message ] : answer.message_set_status))
      elsif (record = result.record_by_memo(type, qbxml.tag(posting)))
        state.delete("search")
        session.update!(posting: nil)
        outbox.confirm!(posting, remote_type: type, remote_id: record.at_xpath("./TxnID")&.text)
      else
        search_on(posting, type, result)
      end
    end

    # The next page, then everything changed since the posting was made, and only
    # then is it taken to be absent.
    def search_on(posting, type, result)
      search = state.fetch("search")
      # Among what changed since, one of the same amount may be it, moved.
      moved = search["changed"].present?
      known = item.postings.sent.where(remote_type: type)
      known = known.where(date: posting.date) unless moved
      search["alike"] ||= result.alike?(posting, type, known_ids: known.pluck(:remote_id), any_date: moved)

      if result.next_page
        search["page"] = result.next_page
      elsif !search["changed"]
        search.merge!("changed" => true, "page" => nil)
      else
        state.delete("search")
        state["absent"] = posting.id
        state["alike"] = search["alike"]
      end
      session.save!
    end

    # Goes on with whatever does not need this account.
    def hold_back(posting, mapping, message, **recheck)
      session.update!(posting: nil)
      outbox.hold!(posting, mapping, problem: message, **recheck)
      nil
    end

    def turn_down(posting, code, message)
      session.update!(posting: nil)
      outbox.reject!(posting, code: code, message: message)
      nil
    end

    def closing_date
      state.dig("company", "closing_date")&.to_date
    end

    def receive_posting(posting, answer)
      type = qbxml.type_in(posting.request_body)
      result = answer.result("#{type}Add")
      return postpone(posting, *answer.message_set_status) if result.nil?
      return postpone(posting, "unclear_answer", problem(:unexpected_answer)) unless result.about?(posting)

      # Repeating an earlier answer, QuickBooks may leave out the transaction.
      remote_id = result.transaction_id(type)
      # An error that names a transaction all the same contradicts itself.
      return postpone(posting, result.code, result.message) if remote_id && result.error?

      if remote_id || result.ok?
        outbox.confirm!(posting, remote_type: type, remote_id: remote_id)
        answered(posting)
      elsif result.refused? && !state["first_time"]
        # The first sending may have been stored all the same.
        outbox.refused_repeat!(posting, code: result.code, message: result.message)
      elsif result.refused_for_now?
        answered(posting)
        outbox.release!(posting, busy_mapping(posting), problem: result.message,
                        recheck_at: (result.not_permitted? ? QuickbooksItem::Outbox::RECHECK_ACCOUNT_AFTER : RECHECK_AFTER).from_now)
      elsif result.refused?
        refuse(posting, result)
      else
        postpone(posting, result.code, result.message)
      end
    end

    # QuickBooks doesn't say which of the two accounts was the trouble. Holding back
    # the one held longer ago takes turns from run to run, so a busy bank account
    # can't keep a category from the other banks for good, nor the other way round.
    def busy_mapping(posting)
      [ posting.counter_mapping, posting.account_mapping ].min_by(&:updated_at)
    end

    def refuse(posting, result)
      answered(posting)
      # The account was removed since Sure found it, so look it up again.
      if result.reference_missing?
        mappings = [ posting.account_mapping, posting.counter_mapping ]
        item.mappings.where(id: mappings).update_all(remote_id: nil)
        known_accounts.forget(mappings)
        session.save!
      end
      outbox.reject!(posting, code: result.code, message: result.message)
    end

    def postpone(posting, code, message)
      message = message.presence || problem(:unclear_answer)
      session.update!(posting: nil)
      outbox.postpone!(posting, code: code.presence || "unclear_answer", message: message)
      item.report_web_connector_problem(message)
      raise Stop.new(message, logged: true)
    end

    # Lets QuickBooks forget the request, but only one that was sent once: an earlier
    # sending of it could still be under way.
    def answered(posting)
      item.update!(answered_request_id: posting.request_id) if state["first_time"]
    end

    # --- Accounts ---

    # @return [String, nil] nil once every mapping has its account, or when the
    #   posting was held back
    def account_request(posting, mappings)
      accounts = known_accounts
      names = accounts.unknown_names(mappings)
      return ask_about_account(posting, mappings.last, "accounts", qbxml.account_query(names), names: names) if names.any?

      mappings.each do |mapping|
        missing = accounts.missing(mapping) or next
        return ask_about_account(posting, mapping, "add_account", qbxml.account_add(**missing.except(:full_name)), names: [ missing[:full_name] ])
      end
      mappings.each { |mapping| assign(mapping, accounts.id_for(mapping)) }
      nil
    end

    def ask_about_account(posting, mapping, step, request, names:)
      counts = state["account_requests"] ||= {}
      counts[mapping.id] = counts.fetch(mapping.id, 0) + 1
      if counts[mapping.id] > ACCOUNT_REQUESTS_PER_MAPPING
        return hold_back(posting, mapping, problem(:account_not_found_out, name: mapping.remote_name, reason: problem(:unclear_answer)))
      end

      ask(step, request, names: names, mapping_id: mapping.id)
    end

    # Only while the mapping still has the name that was looked up.
    def assign(mapping, remote_id)
      updated = item.mappings.where(id: mapping.id, remote_name: mapping.remote_name).update_all(remote_id: remote_id, updated_at: Time.current)
      mapping.remote_id = remote_id if updated.positive?
    end

    def known_accounts
      QuickbooksItem::Desktop::Accounts.new(state["accounts"] ||= {}, home_currency_name: home_currency_name)
    end

    def receive_accounts(posting, answer)
      result = answer.result("AccountQuery")
      # 1 and 500 say that some or all of the names don't exist.
      stop(:unclear_answer) if result.nil?
      return account_failed(posting, :account_not_found_out, result.message, recheck_at: RECHECK_AFTER.from_now) unless result.ok? || result.code.in?(%w[1 500])

      known_accounts.learn(state["names"], result.records("Account"))
      session.save!
    end

    def receive_added_account(posting, answer)
      name = state["names"].first
      result = answer.result("AccountAdd")

      if result&.ok? || result&.records("Account")&.any?
        known_accounts.added(name, result.records("Account").first)
        session.save!
      else
        lasting = result&.refused? && !result.refused_for_now?
        account_failed(posting, :account_not_added, result&.message, **(lasting ? {} : { recheck_at: RECHECK_AFTER.from_now }))
      end
    end

    # Holds back this account whatever went wrong. Ending the run instead would
    # have the next one fail on the same account, and nothing else would ever go.
    def account_failed(posting, reason, message, **recheck)
      mapping = item.mappings.find_by(id: state["mapping_id"])
      return unless posting && mapping

      item.report_web_connector_problem(message.presence || problem(:unclear_answer))
      hold_back(posting, mapping, problem(reason, name: mapping.remote_name, reason: message.presence || problem(:unclear_answer)), **recheck)
    end

    # --- Answers ---

    def receive_answer(step, posting, response)
      answer = QuickbooksItem::Desktop::Answer.new(response)

      case step
      when "company" then meet_company(response, last_chance: true)
      when "currency" then receive_currency(answer)
      when "accounts" then receive_accounts(posting, answer)
      when "add_account" then receive_added_account(posting, answer)
      when "lookup", "posting"
        # The member may have settled it while QuickBooks was looking.
        return session.update!(posting: nil) unless posting&.sending?

        step == "lookup" ? receive_lookup(posting, answer) : receive_posting(posting, answer)
      end
    rescue QuickbooksItem::Desktop::SafeXml::Invalid
      receive_failure(step, posting, code: "unclear_answer", message: problem(:unclear_answer))
    end

    # The Web Connector got no answer from QuickBooks.
    def receive_failure(step, posting, code:, message:)
      unreadable = code.downcase.delete_prefix("0x") == UNREADABLE

      if posting&.sending? && step.in?(%w[lookup posting])
        # On a repeat it says nothing about how the first sending ended.
        return postpone(posting, code, message) unless unreadable && step == "posting" && state["first_time"]

        answered(posting)
        turn_down(posting, code, message)
      elsif step == "add_account" || (step == "accounts" && unreadable)
        account_failed(posting, step == "accounts" ? :account_not_found_out : :account_not_added, message,
                       **(unreadable ? {} : { recheck_at: RECHECK_AFTER.from_now }))
      else
        stop_with(message)
      end
    end

    def finished_after?(step)
      case step
      when "idle" then true
      when "lookup", "posting" then session.posting.nil? && pick_posting.nil?
      else false
      end
    end

    def progress
      (session.postings_count * 100 / [ session.postings_total, 1 ].max).clamp(1, FINISHED - 1)
    end

    def ask(step, request, **details)
      state.merge!("names" => nil, "mapping_id" => nil, "first_time" => nil, **details.stringify_keys)
      session.update!(step: step)
      request
    end

    def fail_with(error)
      session.update!(last_error: error.message)
      outbox.release_unsent!
      item.log_web_connector_problem(error.message) unless error.logged
    end

    def stop(reason, **details)
      stop_with(problem(reason, **details))
    end

    def stop_with(message)
      raise Stop, message.presence || problem(:unclear_answer)
    end

    def problem(reason, **details)
      I18n.t("quickbooks_desktop.problems.#{reason}", **details)
    end
end
