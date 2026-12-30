# A page's text laid out on a character grid as pdf-reader 2.15 did it, which
# AccountStatement::TextMetadataParser reads. Later releases of the gem regroup
# rows and rewrite small raised text, which puts footnote numbers and other
# labels' amounts on a balance's row. Adapted from pdf-reader 2.15.1 (MIT).
class DocumentFile::PageLayout
  # The grid has at most this many rows and columns, so that tiny text cannot
  # ask for gigabytes of spaces.
  MAX_GRID_SIZE = 2_000
  DEFAULT_FONT_SIZE = 12

  # Neighbouring characters joined into the text drawn from one position.
  Word = Struct.new(:x, :y, :width, :font_size, :text) do
    def endx = x + width
    def mean_character_width = width / text.length

    # Top to bottom, then left to right. Words drawn over each other are placed
    # in this order, so it decides which one shows.
    def <=>(other)
      y == other.y ? x <=> other.x : other.y <=> y
    end
  end

  def self.text(page)
    characters = page.runs(merge: false)
    return page.text if characters.empty?

    mediabox = page.rectangles[:MediaBox] || PDF::Reader::Rectangle.new(0, 0, 0, 0)
    new(words(characters), mediabox).to_s
  end

  def self.words(characters)
    lines = characters.reject { |character| character.text == " " }.group_by { |character| character.y.to_i }

    lines.values.flat_map do |line|
      line.sort.each_with_object([]) do |character, words|
        word = words.last

        if word && word.font_size == character.font_size && character.x.between?(word.endx - 3, word.endx + word.font_size)
          word.text << " " unless character.x - word.endx < word.font_size * 0.2
          word.text << character.text
          word.width = character.endx - word.x
        else
          words << Word.new(character.x, character.y, character.width, character.font_size, character.text.dup)
        end
      end
    end.sort
  end
  private_class_method :words

  def initialize(words, mediabox)
    @words = words
    @width = mediabox.width
    @height = mediabox.height
  end

  def to_s
    return "" if @words.empty? || row_count.zero?

    rows = Array.new(row_count) { " " * column_count }
    @words.each { |word| place(word, rows) }

    trimmed(rows).map(&:rstrip).join("\n")
  end

  private
    def place(word, rows)
      column = ((word.x - x_offset) / column_width).round
      row = row_count - ((word.y - y_offset) / row_height).round
      return unless row.between?(0, row_count) && column.between?(0, column_count)

      rows[row - 1][column..(column + word.text.length - 1)] = word.text.dup
    end

    # Blank rows are dropped from the start and the end.
    def trimmed(rows)
      first = rows.index { |row| !row.strip.empty? }
      return [] unless first

      rows[first..rows.rindex { |row| !row.strip.empty? }]
    end

    def row_count
      @row_count ||= (@height / font_size).clamp(0, MAX_GRID_SIZE).floor
    end

    def column_count
      @column_count ||= (@width / median_character_width * 1.05).clamp(0, MAX_GRID_SIZE).floor
    end

    def row_height
      @row_height ||= @height.to_f / row_count
    end

    def column_width
      @column_width ||= @width.to_f / column_count
    end

    def font_size
      @font_size ||= begin
        mean = @words.map(&:font_size).inject(0, :+) / @words.size.to_f
        mean.zero? ? DEFAULT_FONT_SIZE : mean
      end
    end

    def median_character_width
      widths = @words.map(&:mean_character_width).sort
      widths[widths.size / 2]
    end

    def x_offset
      @x_offset ||= @words.map(&:x).min
    end

    def y_offset
      @y_offset ||= [ @words.map(&:y).min, 0 ].min
    end
end
