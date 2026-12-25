# A QuickBooks company in memory, answering as Intuit documents the API:
# creates return the stored object, a repeated request id returns the first
# result, and a refused request creates nothing.
module QuickbooksTestHelper
  class FakeCompany
    attr_reader :accounts, :created, :requests
    attr_accessor :home_currency, :multicurrency

    def initialize(accounts: [])
      @accounts = accounts.each_with_index.map { |(name, type), index| account(index + 1, name, type) }
      @created = []
      @requests = []
      @results = {}
      @failures = []
      @home_currency = "USD"
    end

    # The next create of `resource` raises. `after: true` stores the object
    # first, as when only the answer is lost.
    def fail_next(resource, kind, message: "Refused", after: false)
      @failures << [ resource, kind, message, after ]
    end

    def create(_token, _realm_id, resource, body, request_id:)
      body = body.deep_stringify_keys
      @requests << [ resource, request_id, body ]
      failure = @failures.find { |name, *| name == resource }
      @failures.delete(failure)
      raise Provider::QuickbooksOnline::Error.new(failure[2], failure[1]) if failure && !failure[3]

      result = @results[request_id] ||= store(resource, body)
      raise Provider::QuickbooksOnline::Error.new(failure[2], failure[1]) if failure
      result
    end

    def find_transaction(_token, _realm_id, resource, date:, marker:)
      of(resource).find { |object| object["TxnDate"] == date.iso8601 && object["PrivateNote"].end_with?(marker) }
    end

    # Forgets which requests it answered, as QuickBooks may after a while.
    def forget_requests = @results.clear

    def of(resource) = created.select { |name, _| name == resource }.map(&:last)

    def account_id(name) = accounts.find { |account| account["FullyQualifiedName"] == name }&.fetch("Id")

    def preferences(*) = { "CurrencyPrefs" => { "HomeCurrency" => { "value" => home_currency }, "MultiCurrencyEnabled" => multicurrency } }
    def revoke(*) = nil
    def company_info(*) = { "CompanyName" => "Test Company" }

    # accounts(token, realm_id) is the API call; accounts alone the chart.
    alias_method :chart, :accounts
    def accounts(*) = chart

    private
      def store(resource, body)
        if resource == "Account"
          parent = chart.find { |row| row["Id"] == body.dig("ParentRef", "value") }
          path = [ parent&.fetch("FullyQualifiedName"), body["Name"] ].compact.join(":")
          raise Provider::QuickbooksOnline::Error.new("Duplicate Name Exists Error", :rejected) if account_id(path)
          chart << account(chart.size + 1, path, body["AccountType"])
          return chart.last
        end

        object = body.merge("Id" => (100 + @created.size).to_s, "SyncToken" => "0")
        @created << [ resource, object ]
        object
      end

      def account(id, path, type)
        { "Id" => id.to_s, "Name" => path.split(":").last, "FullyQualifiedName" => path, "AccountType" => type }
      end
  end

  def quickbooks_company(...)
    FakeCompany.new(...).tap { |company| QuickbooksConnection.any_instance.stubs(:provider).returns(company) }
  end

  # user: the admin who connected, by default one with preview features on.
  def quickbooks_connection(user: users(:family_admin), accounts:, **attributes)
    user.update!(preferences: user.preferences.to_h.merge("preview_features_enabled" => true), role: "admin")
    QuickbooksConnection.create!({
      family: user.family, user: user, environment: "sandbox", status: "connected", realm_id: "9130000000000001",
      access_token: "access", refresh_token: "refresh", access_token_expires_at: 1.hour.from_now,
      start_on: Date.new(2020, 3, 1), account_ids: accounts.map(&:id)
    }.merge(attributes))
  end
end
