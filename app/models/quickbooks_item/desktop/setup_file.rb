# The .qwc file that adds a connection to the QuickBooks Web Connector. The
# password is not in it: the member types it in there.
class QuickbooksItem::Desktop::SetupFile
  RUN_EVERY_MINUTES = 30

  # @param service_url [String] where the Web Connector calls Sure
  # @param support_url [String] a page on the same host, as Intuit asks
  def initialize(item, service_url:, support_url:)
    @item = item
    @service_url = service_url
    @support_url = support_url
  end

  def filename
    "#{Rails.configuration.x.product_name.parameterize.presence || "quickbooks"}.qwc"
  end

  def to_xml
    Nokogiri::XML::Builder.new(encoding: "utf-8") do |xml|
      xml.QBWCXML do
        # The Web Connector lists connections by this name, so two must not share it.
        xml.AppName "#{Rails.configuration.x.product_name} #{item.id.first(4).upcase}"
        xml.AppID ""
        xml.AppURL service_url
        xml.AppDescription I18n.t("quickbooks_desktop.setup_file.description").first(80)
        xml.AppSupport support_url
        xml.UserName item.web_connector_username
        xml.OwnerID QuickbooksItem::Desktop::Qbxml::OWNER_ID
        xml.FileID item.web_connector_file_id
        xml.QBType "QBFS"
        xml.Scheduler { xml.RunEveryNMinutes RUN_EVERY_MINUTES }
        xml.Style "Document"
        xml.PersonalDataPref "pdpNotNeeded"
        xml.UnattendedModePref "umpOptional"
        xml.IsReadOnly "false"
      end
    end.to_xml
  end

  private
    attr_reader :item, :service_url, :support_url
end
