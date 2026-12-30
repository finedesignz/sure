# Stand-ins for PDF::Reader pages, for tests about which pages are read and what
# is made of their text rather than how a page is laid out.
module PdfPageTestHelper
  private
    def pdf_page(text)
      stub("PDF page").tap { |page| DocumentFile::PageLayout.stubs(:text).with(page).returns(text) }
    end
end
