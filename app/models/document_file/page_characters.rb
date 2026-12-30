# A page's characters as pdf-reader 2.15.1 measured them, so that
# DocumentFile::PageLayout puts them where 2.15.1 did: tilted text keeps its
# size, horizontal scaling does not change widths, /ActualText does not replace
# what is drawn, and word spacing follows the space character.
class DocumentFile::PageCharacters < PDF::Reader::PageTextReceiver
  class State < PDF::Reader::PageState
    def font_size
      @font_size ||= begin
        _, zero = trm_transform(0, 0)
        _, one = trm_transform(1, 1)
        (zero - one).abs.round(10)
      end
    end

    def horizontal_scaling = 1
  end

  def self.on(page)
    receiver = new
    page.walk(receiver)
    receiver.characters
  end

  def initialize
    super
    @characters = []
  end

  def page=(page)
    super
    @state = State.new(page)
  end

  def characters
    return [] if @characters.empty?

    # Zero-width characters, combining accents among them, are not laid out.
    runs(merge: false, skip_zero_width: false).reject { |run| run.width == 0 }
  end

  def begin_marked_content_with_pl(_tag, _properties) = nil

  def end_marked_content = nil

  private
    def word_space?(glyph_code)
      @state.current_font.to_utf8(glyph_code) == " "
    end
end
