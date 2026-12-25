require "application_system_test_case"

# Charts set their amounts in a column beside the plot. Currencies written with
# a longer prefix than "$" need a wider one than the usual.
class ChartAmountAxisTest < ApplicationSystemTestCase
  CURRENCIES = %w[USD CAD CHF MXN].freeze

  setup do
    user = users(:family_admin)
    user.update!(preferences: (user.preferences || {}).merge("preview_features_enabled" => true))
    sign_in user
    page.driver.browser.manage.window.resize_to(1400, 900)
  end

  test "the spending chart keeps long amounts inside the chart" do
    visit root_path
    chart = "#main [data-controller~='spending-chart']"
    points = [ 1, 15, 30 ].map { |day| { day: day, value: day * 5000, date_formatted: day.to_s } }

    assert_amounts_inside chart, "spending-chart", { days: 30, current: points, comparisons: [] }
  end

  test "the category trend chart keeps long amounts inside the chart" do
    visit reports_path(period_type: :custom, start_date: 2.years.ago.beginning_of_year.to_date, end_date: Date.current.end_of_month.to_date)
    click_button I18n.t("reports.trends.category_trend.select")
    find("label", text: categories(:food_and_drink).display_name).click
    click_button I18n.t("reports.trends.category_trend.apply")

    values = [ 1, 2, 3 ].map { |month| { date: "2026-0#{month}-01", label: "M#{month}", value: month * 50_000 } }

    assert_amounts_inside "[data-controller='multi-series-chart']", "multi-series-chart",
      { granularity: "month", series: [ { name: "Food", color: "red", values: values } ] }
  end

  private
    def assert_amounts_inside(chart, controller, data)
      assert_selector "#{chart} svg"

      CURRENCIES.each do |currency|
        # Both charts draw again on turbo:load, from their current attributes.
        page.execute_script(<<~JS, chart, controller, currency, data.to_json)
          const [selector, name, currency, data] = arguments;
          const element = document.querySelector(selector);
          element.setAttribute(`data-${name}-currency-value`, currency);
          element.setAttribute(`data-${name}-data-value`, data);
          document.dispatchEvent(new Event("turbo:load"));
        JS

        assert_selector "#{chart} svg text", text: "150K"
        outside = page.evaluate_script(<<~JS, chart)
          ((selector) => {
            const svg = document.querySelector(selector + " svg");
            const bounds = svg.getBoundingClientRect();
            return Array.from(svg.querySelectorAll("text"))
              .filter((label) => label.textContent.includes("K"))
              .map((label) => [label.textContent, label.getBoundingClientRect()])
              .filter(([, box]) => box.left < bounds.left - 0.5 || box.right > bounds.right + 0.5)
              .map(([text]) => text);
          })(arguments[0])
        JS

        assert_empty outside, "#{currency} amounts run past the chart's edge"
      end
    end
end
