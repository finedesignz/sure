class DS::StatTile < DesignSystemComponent
  # One labelled figure with an optional line of supporting text under it, for
  # a row of summary numbers inside a shared card. The tile has no surface of
  # its own: the parent supplies the card and the dividers between tiles.
  #
  #   <div class="grid grid-cols-1 sm:grid-cols-3 bg-container rounded-xl shadow-border-xs divide-y sm:divide-y-0 sm:divide-x divide-subdued">
  #     <%= render DS::StatTile.new(label: t(".a_year"), value: format_money(total), note: t(".per_month", ...)) %>
  #   </div>
  #
  # The figure is an amount, so it takes the privacy mask; pass `mask_note: true`
  # when the note carries an amount too.
  def initialize(label:, value:, note: nil, mask_note: false, **opts)
    @label = label
    @value = value
    @note = note
    @mask_note = mask_note
    @opts = opts
  end

  erb_template <<~ERB
    <%= content_tag :div, class: class_names("p-4 space-y-1", @opts[:class]), **@opts.except(:class) do %>
      <p class="text-sm text-secondary"><%= @label %></p>
      <p class="text-primary font-medium text-xl privacy-sensitive"><%= @value %></p>
      <% if @note.present? %>
        <p class="<%= class_names("text-xs text-secondary", ("privacy-sensitive" if @mask_note)) %>"><%= @note %></p>
      <% end %>
    <% end %>
  ERB
end
