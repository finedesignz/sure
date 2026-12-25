# The money QuickBooks already has, to keep any of it from being booked again.
#
# An entry's own posting is found by its id. But the same money can come back
# under another entry: the other leg of a transfer matched or unmatched since,
# the parts of a transaction split since, new parts replacing sent ones, or an
# account deleted and imported again. So postings are compared leg by leg:
#
#   * a leg that shares an entry, or a split parent, with a posted leg is the
#     same money. Only parts of one split still standing side by side differ.
#   * a posted leg whose entry is gone also claims one leg of the same date and
#     amount, as entries made anew get new ids.
class Quickbooks::Booked
  def initialize(postings)
    @by_id = Hash.new { |hash, id| hash[id] = [] }
    @lost = Hash.new { |hash, key| hash[key] = [] }
    postings = postings.select(&:posted?)
    @existing = Entry.where(id: postings.flat_map { |posting| posting.legs.map { |leg| leg["entry_id"] } }).pluck(:id).to_set
    postings.each { |posting| add(posting) }
  end

  def add(posting, just_sent: false)
    posting.legs.each do |leg|
      existing << leg["entry_id"] if just_sent
      leg.values_at("entry_id", "parent_id").compact.each { |id| by_id[id] << [ posting, leg ] }
      lost[leg.values_at("date", "cents")] << [ posting, leg ] unless existing.include?(leg["entry_id"])
    end
  end

  # The posting now belongs to entries made anew, by its new legs.
  def move(posting, from:)
    from.each do |leg|
      [ *leg.values_at("entry_id", "parent_id").compact.map { |id| by_id[id] }, lost[leg.values_at("date", "cents")] ]
        .each { |claims| claims.reject! { |claimed, _| claimed == posting } }
    end
    add(posting, just_sent: true)
  end

  # Postings that already carry money of this line. A lost leg is claimed by
  # one line, one of its name if it can be, so it does not hold back every
  # transaction of that day and amount.
  def carrying(line)
    line.legs.flat_map do |leg|
      shared = leg.values_at("entry_id", "parent_id").compact.flat_map { |id| by_id[id] }
        .reject { |_, posted_leg| standing_parts?(leg, posted_leg) }
      shared.presence || claim(leg, line.entry.name)
    end.map(&:first).uniq
  end

  # Of those, the one this line is the exact return of, after its entry was
  # deleted and made anew: the same money, name and kind of transaction.
  def returned(line, postings)
    postings.find do |posting|
      posting.description == line.entry.name && posting.kind == line.kind.to_s && posting.legs.size == line.legs.size &&
        posting.legs.zip(line.legs).all? { |was, is| was.values_at("date", "cents") == is.values_at("date", "cents") && !existing.include?(was["entry_id"]) }
    end
  end

  private
    attr_reader :by_id, :lost, :existing

    def standing_parts?(leg, posted_leg)
      leg["parent_id"] && leg["parent_id"] == posted_leg["parent_id"] && leg["entry_id"] != posted_leg["entry_id"] && existing.include?(posted_leg["entry_id"])
    end

    def claim(leg, name)
      claims = lost[leg.values_at("date", "cents")]
      index = claims.index { |posting, _| posting.description == name } || 0

      [ claims.delete_at(index) ].compact
    end
end
