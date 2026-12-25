require "test_helper"

class TransactionFollowupsTest < ActiveSupport::TestCase
  include EntriesTestHelper

  setup do
    @family = families(:dylan_family)
    @admin = users(:family_admin)
    @member = users(:family_member)
  end

  test "totals are kept apart per currency" do
    dollars = [ flag(amount: 40), flag(amount: 2.5) ]
    euros = flag(amount: 10, currency: "EUR")

    totals = TransactionReimbursement.totals(dollars + [ euros ])

    assert_equal [ Money.new(10, "EUR"), Money.new(42.5, "USD") ], totals
  end

  test "a flagged part takes over from the whole, and unflagging it hands back" do
    parent = create_transaction(account: accounts(:depository), amount: 100)
    whole = parent.transaction.create_reimbursement!
    parts = parent.split!([ { name: "Theirs", amount: 30 }, { name: "Mine", amount: 70 } ])

    assert_equal [ whole ], TransactionReimbursement.owed.to_a

    part = parts.first.transaction.create_reimbursement!
    assert_equal [ part ], TransactionReimbursement.owed.to_a

    part.destroy!
    assert_equal [ whole ], TransactionReimbursement.owed.to_a
  end

  test "a split is never counted twice, whatever happens to the flag on the whole" do
    parent = create_transaction(account: accounts(:depository), amount: 100)
    whole = parent.transaction.create_reimbursement!(reimbursed_on: Date.current)
    parts = parent.split!([ { name: "Theirs", amount: 30 }, { name: "Mine", amount: 70 } ])
    part = parts.first.transaction.create_reimbursement!

    whole.update!(reimbursed_on: nil)

    assert_equal [ part ], TransactionReimbursement.owed.to_a
  end

  test "a split can't be removed or changed while a part is marked paid back" do
    parent = create_transaction(account: accounts(:depository), amount: 100)
    whole = parent.transaction.create_reimbursement!
    parts = parent.split!([ { name: "Theirs", amount: 30 }, { name: "Mine", amount: 70 } ])
    paid = parts.first.transaction.create_reimbursement!(reimbursed_on: Date.current)
    unpaid = parts.last.transaction.create_reimbursement!

    assert_raises(Entry::SplitPartPaidBackError) { parent.unsplit! }
    assert_raises(Entry::SplitPartPaidBackError) { parent.resplit!([ { name: "All", amount: 100 } ]) }
    assert_equal [ unpaid ], TransactionReimbursement.owed.to_a

    paid.update!(reimbursed_on: nil)
    parent.unsplit!

    assert_equal [ whole ], TransactionReimbursement.owed.to_a
  end

  test "a flag left on what became income or a transfer is not owed" do
    income = flag(amount: 40)
    income.entry.update!(amount: -40)
    payment = flag(amount: 50)
    payment.txn.update!(kind: "cc_payment")

    assert_empty TransactionReimbursement.owed
  end

  test "only money going out that is not a transfer can be reimbursed" do
    assert create_transaction(amount: 10).transaction.reimbursable_expense?
    assert_not create_transaction(amount: -10).transaction.reimbursable_expense?

    transfer = create_transfer(from_account: accounts(:depository), to_account: accounts(:credit_card), amount: 10)
    assert_not transfer.outflow_transaction.reimbursable_expense?
  end

  test "a user sees only the follow-ups of accounts they can reach, and changes only annotatable ones" do
    owned = flag(amount: 10, account: accounts(:investment))
    full = flag(amount: 10, account: accounts(:depository))
    read_only = flag(amount: 10, account: accounts(:credit_card))

    visible = TransactionReimbursement.visible_to(@member)
    assert_includes visible, full
    assert_includes visible, read_only
    assert_not_includes visible, owned

    annotatable = TransactionReimbursement.annotatable_by(@member)
    assert_includes annotatable, full
    assert_not_includes annotatable, read_only
  end

  test "an answer closes a question and clearing it opens the question again" do
    question = create_transaction.transaction.questions.create!(question: " What was this? ")

    assert_equal "What was this?", question.question
    assert question.open?

    question.update!(answer: "Office chairs")
    assert_not question.open?

    question.update!(answer: "  ")
    assert question.open?

    question.update!(answer: "Office chairs")
    question.reopen!
    assert question.open?
    assert_equal "Office chairs", question.answer

    question.record_answer("Office chairs")
    assert_not question.open?
  end

  test "follow-ups are removed with their transaction" do
    entry = create_transaction
    entry.transaction.create_reimbursement!
    entry.transaction.questions.create!(question: "Why?")

    assert_difference [ "TransactionReimbursement.count", "TransactionQuestion.count" ], -1 do
      entry.destroy!
    end
  end

  test "merging a pending transaction keeps its follow-ups on the posted one" do
    account = accounts(:depository)
    posted = create_transaction(account: account, amount: 25, name: "Cafe")
    pending = create_transaction(account: account, amount: 25, name: "Cafe")
    pending.transaction.update!(extra: {
      "plaid" => { "pending" => true },
      "potential_posted_match" => { "entry_id" => posted.id }
    })
    pending.transaction.create_reimbursement!(owed_by: "Acme")
    pending.transaction.questions.create!(question: "Who was there?")
    # Loaded before the merge, as a controller would have them.
    pending.transaction.reimbursement
    pending.transaction.questions.to_a

    assert pending.transaction.merge_with_duplicate!

    assert_equal "Acme", posted.transaction.reload.reimbursement.owed_by
    assert_equal [ "Who was there?" ], posted.transaction.questions.map(&:question)
  end

  test "a reimbursement already on the posted transaction wins a merge" do
    account = accounts(:depository)
    posted = create_transaction(account: account, amount: 25)
    pending = create_transaction(account: account, amount: 25)
    pending.transaction.update!(extra: {
      "plaid" => { "pending" => true },
      "potential_posted_match" => { "entry_id" => posted.id }
    })
    posted.transaction.create_reimbursement!(owed_by: "Kept")
    pending.transaction.create_reimbursement!(owed_by: "Dropped")

    assert pending.transaction.merge_with_duplicate!

    assert_equal "Kept", posted.transaction.reload.reimbursement.owed_by
    assert_equal 1, TransactionReimbursement.count
  end

  test "exported follow-ups come back on import" do
    source = Family.create!(name: "Source Family", currency: "USD", locale: "en", date_format: "%Y-%m-%d")
    account = source.accounts.create!(name: "Checking", balance: 0, currency: "USD", accountable: Depository.new)
    entry = create_transaction(account: account, amount: 12, name: "Parking")
    entry.transaction.create_reimbursement!(owed_by: "Acme", reimbursed_on: Date.new(2026, 3, 4))
    entry.transaction.questions.create!(question: "Which visit?", answer: "The March one")
    entry.transaction.questions.create!(question: "Receipt?")
    entry.transaction.questions.create!(question: "Receipt?", answer: "Lost").reopen!
    split = create_transaction(account: account, amount: 80, name: "Hotel")
    split.transaction.create_reimbursement!(owed_by: "Globex")
    split.transaction.questions.create!(question: "Whole stay?")
    split.split!([ { name: "Room", amount: 60 }, { name: "Minibar", amount: 20 } ])

    ndjson = nil
    Zip::File.open_buffer(Family::DataExporter.new(source).generate_export) { |zip| ndjson = zip.read("all.ndjson") }
    target = families(:empty)
    Family::DataImporter.new(target, ndjson).import!

    imported = target.entries.find_by!(name: "Parking").transaction
    assert_equal "Acme", imported.reimbursement.owed_by
    assert_equal Date.new(2026, 3, 4), imported.reimbursement.reimbursed_on

    assert_equal 3, imported.questions.size
    answered = imported.questions.find_by!(question: "Which visit?")
    assert_equal "The March one", answered.answer
    assert_equal entry.transaction.questions.find_by!(question: "Which visit?").answered_at.to_i, answered.answered_at.to_i
    repeated = imported.questions.where(question: "Receipt?")
    assert repeated.all?(&:open?)
    assert_equal [ "", "Lost" ], repeated.map { |question| question.answer.to_s }.sort

    parent = target.entries.find_by!(name: "Hotel").transaction
    assert_equal "Globex", parent.reimbursement.owed_by
    assert_equal [ "Whole stay?" ], parent.questions.map(&:question)
  end

  test "an unreadable answer time in a file leaves the question as it was" do
    source = Family.create!(name: "Source Family", currency: "USD", locale: "en", date_format: "%Y-%m-%d")
    account = source.accounts.create!(name: "Checking", balance: 0, currency: "USD", accountable: Depository.new)
    create_transaction(account: account, amount: 12, name: "Parking").transaction.questions.create!(question: "Which visit?", answer: "March")

    ndjson = nil
    Zip::File.open_buffer(Family::DataExporter.new(source).generate_export) { |zip| ndjson = zip.read("all.ndjson") }
    target = families(:empty)
    Family::DataImporter.new(target, ndjson.gsub(/"answered_at":"[^"]+"/, '"answered_at":"99999-01-01T00:00:00Z"')).import!

    assert_not target.entries.find_by!(name: "Parking").transaction.questions.sole.open?
  end

  test "an unreadable paid back date in a file does not reopen what was paid" do
    reimbursement = flag(amount: 12, reimbursed_on: Date.new(2026, 3, 4))
    importer = Family::DataImporter.new(families(:dylan_family), "")
    importer.instance_variable_get(:@id_mappings)[:transactions]["old"] = reimbursement.transaction_id

    importer.send(:import_transaction_reimbursements, [ { "data" => { "transaction_id" => "old", "reimbursed_on" => "not-a-date" } } ])
    assert_equal Date.new(2026, 3, 4), reimbursement.reload.reimbursed_on

    importer.send(:import_transaction_reimbursements, [ { "data" => { "transaction_id" => "old", "reimbursed_on" => nil } } ])
    assert_nil reimbursement.reload.reimbursed_on
  end

  test "a follow-up for a transaction since removed is skipped" do
    importer = Family::DataImporter.new(families(:dylan_family), "")
    importer.instance_variable_get(:@id_mappings)[:transactions]["gone"] = SecureRandom.uuid

    assert_no_difference [ "TransactionReimbursement.count", "TransactionQuestion.count" ] do
      importer.send(:import_transaction_reimbursements, [ { "data" => { "transaction_id" => "gone" } } ])
      importer.send(:import_transaction_questions, [ { "data" => { "transaction_id" => "gone", "question" => "Why?" } } ])
    end
  end

  test "a date the database cannot hold is no date" do
    assert_nil TransactionReimbursement.parse_date("0000-01-01")
    assert_nil TransactionReimbursement.parse_date("2026-13-01")
    assert_equal Date.new(2026, 3, 4), TransactionReimbursement.parse_date("2026-03-04")
  end

  private
    def flag(account: accounts(:depository), reimbursed_on: nil, **attributes)
      create_transaction(account: account, **attributes).transaction.create_reimbursement!(reimbursed_on: reimbursed_on)
    end
end
