# A page's characters as pdf-reader 2.15.1 measured them, so that
# DocumentFile::PageLayout puts them where 2.15.1 did: tilted text keeps its
# size, horizontal scaling does not change widths, /ActualText does not replace
# what is drawn, word spacing follows the space character, and the page and its
# crop box turn as they did. It overrides pdf-reader internals, so the Gemfile
# holds the gem to one minor version.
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

    def process_glyph_displacement(...)
      super
      @font_size = nil
    end
  end

  module PageGeometry
    def rotate
      value = attributes[:Rotate].to_i
      [ 90, 180, 270 ].include?(value) ? value : 0
    end

    def rectangles
      media = objects.deref_array_of_numbers(attributes[:MediaBox]) || []
      crop = objects.deref_array_of_numbers(attributes[:CropBox]) || media

      { MediaBox: turned(media), CropBox: turned(crop) }
    rescue ArgumentError => e
      raise PDF::Reader::MalformedPDFError, e.message
    end

    private
      def turned(box)
        PDF::Reader::Rectangle.from_array(box).tap { |rectangle| rectangle.apply_rotation(rotate) }
      end
  end

  def self.on(page)
    page.extend(PageGeometry)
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

    # Spaces and zero-width characters, combining accents among them, are not laid
    # out. They go before the overlap filter, whose time grows with the square of
    # their number.
    shown = runs(merge: false, skip_zero_width: false, skip_overlapping: false)
      .reject { |run| run.text == " " || run.endx <= run.x }
    PDF::Reader::OverlappingRunsFilter.exclude_redundant_runs(shown)
  end

  def begin_marked_content_with_pl(_tag, _properties) = nil

  def end_marked_content = nil

  private
    def word_space?(glyph_code)
      @state.current_font.to_utf8(glyph_code) == " "
    end
end
