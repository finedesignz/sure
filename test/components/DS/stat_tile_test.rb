require "test_helper"

class DS::StatTileTest < ViewComponent::TestCase
  test "renders the label, the figure and the note" do
    render_inline(DS::StatTile.new(label: "A year", value: "$96.00", note: "$8.00 a month", mask_note: true))

    assert_selector "p.text-secondary", text: "A year"
    assert_selector "p.text-primary.font-medium.privacy-sensitive", text: "$96.00"
    assert_selector "p.text-xs.privacy-sensitive", text: "$8.00 a month"
  end

  test "the note is optional" do
    render_inline(DS::StatTile.new(label: "Active", value: "3"))

    assert_selector "p.text-primary", text: "3"
    assert_no_selector "p.text-xs"
  end

  test "a note that is not an amount is left unmasked" do
    render_inline(DS::StatTile.new(label: "Active", value: "3", note: "subscriptions"))

    assert_selector "p.text-xs", text: "subscriptions"
    assert_no_selector "p.text-xs.privacy-sensitive"
  end

  test "passthrough class merges onto the tile" do
    render_inline(DS::StatTile.new(label: "A", value: "1", class: "custom-x"))

    assert_selector "div.custom-x.p-4"
  end
end
