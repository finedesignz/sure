# A question someone has about a transaction, open until it is answered.
class TransactionQuestion < ApplicationRecord
  include TransactionFollowup

  MAX_LENGTH = 2_000

  belongs_to :asked_by, class_name: "User", optional: true

  normalizes :question, :answer, with: ->(value) { value.gsub("\r\n", "\n").strip.presence }

  validates :question, presence: true, length: { maximum: MAX_LENGTH }
  validates :answer, length: { maximum: MAX_LENGTH }

  # Saving an answer closes the question; clearing it opens the question again.
  before_save :stamp_answered_at, if: :answer_changed?

  scope :open, -> { where(answered_at: nil) }
  scope :answered, -> { where.not(answered_at: nil) }

  def open?
    answered_at.nil?
  end

  # From the answer form. It closes the question even when the text is the one
  # kept from before it was reopened.
  def record_answer(text)
    self.answer = text
    answer_will_change!
    save
  end

  def reopen!
    update!(answered_at: nil)
  end

  private
    def stamp_answered_at
      self.answered_at = answer.present? ? Time.current : nil
    end
end
