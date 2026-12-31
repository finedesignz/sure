# A single-sheet workbook with a bold, frozen header row, a date column and
# numeric amount columns. Written straight to the OOXML package with rubyzip
# (already a dependency), which is all a flat table needs.
class BalanceSheetExport::Xlsx
  EXCEL_EPOCH = Date.new(1899, 12, 30)
  XML_HEADER = %(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n).freeze
  INVALID_XML_CHARS = /[^\u0009\u000A\u000D\u0020-\uD7FF\uE000-\uFFFD\u{10000}-\u{10FFFF}]/

  # Style ids into styles.xml's cellXfs.
  HEADER_STYLE = 1
  DATE_STYLE = 2
  AMOUNT_STYLE = 3

  # `rows` start with a Date, then numeric amounts.
  def initialize(sheet_name:, header:, rows:, decimal_places: 2)
    @sheet_name = sheet_name
    @header = header
    @rows = rows
    @decimal_places = decimal_places
  end

  def to_binary
    Zip::OutputStream.write_buffer do |zip|
      files.each do |path, content|
        zip.put_next_entry(path)
        zip.write(content)
      end
    end.string
  end

  private
    attr_reader :sheet_name, :header, :rows, :decimal_places

    def amount_format
      decimal_places.zero? ? "#,##0" : "#,##0.#{"0" * decimal_places}"
    end

    def files
      {
        "[Content_Types].xml" => content_types_xml,
        "_rels/.rels" => root_rels_xml,
        "xl/workbook.xml" => workbook_xml,
        "xl/_rels/workbook.xml.rels" => workbook_rels_xml,
        "xl/styles.xml" => styles_xml,
        "xl/worksheets/sheet1.xml" => sheet_xml
      }
    end

    def content_types_xml
      XML_HEADER + <<~XML
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>
          <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        </Types>
      XML
    end

    def root_rels_xml
      XML_HEADER + <<~XML
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
      XML
    end

    def workbook_xml
      XML_HEADER + <<~XML
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets><sheet name="#{escape(safe_sheet_name)}" sheetId="1" r:id="rId1"/></sheets>
        </workbook>
      XML
    end

    def workbook_rels_xml
      XML_HEADER + <<~XML
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/>
          <Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/>
        </Relationships>
      XML
    end

    def styles_xml
      XML_HEADER + <<~XML
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <numFmts count="2"><numFmt numFmtId="164" formatCode="yyyy\\-mm\\-dd"/><numFmt numFmtId="165" formatCode="#{amount_format}"/></numFmts>
          <fonts count="2"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font></fonts>
          <fills count="2"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill></fills>
          <borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders>
          <cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs>
          <cellXfs count="4">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
            <xf numFmtId="0" fontId="1" fillId="0" borderId="0" xfId="0" applyFont="1"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
            <xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/>
          </cellXfs>
          <cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles>
        </styleSheet>
      XML
    end

    def sheet_xml
      body = [ header_row_xml, *rows.each_with_index.map { |row, index| data_row_xml(row, index + 2) } ].join

      XML_HEADER + <<~XML
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <sheetViews><sheetView workbookViewId="0"><pane xSplit="1" ySplit="1" topLeftCell="B2" activePane="bottomRight" state="frozen"/></sheetView></sheetViews>
          <cols>
            <col min="1" max="1" width="12" customWidth="1"/>
            <col min="2" max="#{header.length}" width="20" customWidth="1"/>
          </cols>
          <sheetData>#{body}</sheetData>
        </worksheet>
      XML
    end

    def header_row_xml
      cells = header.each_with_index.map { |label, index| string_cell(index, 1, label, HEADER_STYLE) }
      %(<row r="1">#{cells.join}</row>)
    end

    def data_row_xml(row, row_number)
      cells = row.each_with_index.map do |value, index|
        if value.is_a?(Date)
          number_cell(index, row_number, (value - EXCEL_EPOCH).to_i, DATE_STYLE)
        else
          amount = value.to_d.round(decimal_places).to_d # round(0) returns an Integer
          amount = 0.to_d if amount.zero? # never write "-0.0"
          number_cell(index, row_number, amount.to_s("F"), AMOUNT_STYLE)
        end
      end

      %(<row r="#{row_number}">#{cells.join}</row>)
    end

    def string_cell(column_index, row_number, text, style)
      %(<c r="#{reference(column_index, row_number)}" s="#{style}" t="inlineStr"><is><t>#{escape(text)}</t></is></c>)
    end

    def number_cell(column_index, row_number, number, style)
      %(<c r="#{reference(column_index, row_number)}" s="#{style}"><v>#{number}</v></c>)
    end

    # Zero-based column index to a spreadsheet reference: 0 => A1, 26 => AA1.
    def reference(column_index, row_number)
      letters = +""
      index = column_index

      loop do
        letters.prepend((65 + index % 26).chr)
        index = index / 26 - 1
        break if index.negative?
      end

      "#{letters}#{row_number}"
    end

    # Sheet names are limited to 31 characters and exclude : \ / ? * [ ].
    def safe_sheet_name
      sheet_name.to_s.gsub(/[:\\\/?*\[\]]/, " ").strip.first(31).presence || "Sheet1"
    end

    def escape(text)
      CGI.escapeHTML(text.to_s.gsub(INVALID_XML_CHARS, ""))
    end
end
