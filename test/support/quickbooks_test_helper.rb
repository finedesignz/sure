module QuickbooksTestHelper
  include EntriesTestHelper

  # A connected, sending QuickBooks connection for the checking account and the
  # credit card. `edition` is the one under test.
  def create_quickbooks_item(edition: "online", accounts: [ accounts(:depository), accounts(:credit_card) ], **attributes)
    item = QuickbooksItem.create!({
      family: families(:dylan_family), user: users(:family_admin), edition: edition, name: "Test Company",
      company_key: "company-1", home_currency: "USD", start_date: 30.days.ago.to_date,
      connected_at: Time.current, sending_enabled: true
    }.merge(edition == "online" ? online_credentials : {}).merge(attributes))
    let_manage_quickbooks(item.user)
    item = QuickbooksItem.find(item.id)
    accounts.each { |account| item.chart.for_account(account).update!(enabled: true) }
    # Fixture transactions are not under test.
    Entry.where(account: item.selectable_accounts, entryable_type: "Transaction").update_all(date: 1.year.ago.to_date)
    item
  end

  def online_credentials
    { company_key: "sandbox:4620816365", environment: "sandbox", client_id: "client", client_secret: "client-secret",
      access_token: "access-1", refresh_token: "refresh-1", access_token_expires_at: 50.minutes.from_now }
  end

  # Connections belong to admins who turned on preview features.
  def let_manage_quickbooks(user)
    user.update!(role: "admin") unless user.admin?
    user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
  end

  # A transaction old enough to have settled.
  def create_settled_transaction(attributes = {})
    attributes = { category: categories(:food_and_drink), date: 5.days.ago.to_date }.merge(attributes)
    create_transaction(attributes).tap { |entry| entry.update_columns(created_at: 3.days.ago) }
  end

  def split_settled(entry, *amounts)
    entry.split!(amounts.map { |amount| { name: "Part #{amount}", amount: amount, category_id: categories(:food_and_drink).id } })
    entry.child_entries.each { |child| child.update_columns(created_at: 3.days.ago) }
  end

  def create_settled_transfer(amount: 250, from: accounts(:depository), to: accounts(:credit_card), status: "confirmed")
    outflow = create_settled_transaction(account: from, amount: amount, name: "Card payment", category: nil)
    inflow = create_settled_transaction(account: to, amount: -amount, name: "Payment received", category: nil)
    Transfer.create!(outflow_transaction: outflow.entryable, inflow_transaction: inflow.entryable, status: status)
  end
end
