# Parses XML from outside. Document types are refused altogether, so there are no
# entities to expand and no files or addresses to fetch.
module QuickbooksItem::Desktop::SafeXml
  Invalid = Class.new(StandardError)

  def self.parse(xml)
    raise Invalid, "Document types are not allowed" if xml.to_s.match?(/<!DOCTYPE/i)

    # The text is UTF-8 by now, whatever its declaration still says.
    document = Nokogiri::XML(xml.to_s, nil, "UTF-8") { |config| config.strict.nonet }
    raise Invalid, "Not an XML document" if document.root.nil? || document.internal_subset

    document
  rescue Nokogiri::XML::SyntaxError, ArgumentError, Encoding::CompatibilityError
    raise Invalid, "Not a well-formed XML document"
  end
end
