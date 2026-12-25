Rails.application.configure do
  # Keys of the Intuit developer app this installation signs in with. The
  # sandbox reaches only Intuit's test companies, so a real company takes an
  # explicit QUICKBOOKS_ENVIRONMENT=production.
  config.x.quickbooks.client_id = ENV["QUICKBOOKS_CLIENT_ID"].presence
  config.x.quickbooks.client_secret = ENV["QUICKBOOKS_CLIENT_SECRET"].presence
  config.x.quickbooks.environment = ENV["QUICKBOOKS_ENVIRONMENT"] == "production" ? "production" : "sandbox"
end
