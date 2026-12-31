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
      { granularity: "month", series: [ { name: "Food", values: values } ] }
    assert_redraws_when_a_font_loads "[data-controller='multi-series-chart']"
  end

  # A long currency's column is more than a quarter of a small chart, and still
  # keeps its width while a resize stretches the drawing.
  test "the spending chart's amount column keeps its width while a resize stretches the drawing" do
    visit root_path
    chart = "#main [data-controller~='spending-chart']"
    assert_selector "#{chart} svg"

    widths = page.evaluate_async_script(<<~JS, chart)
      const [selector, done] = arguments;
      const element = document.querySelector(selector);
      const column = () => {
        const svg = element.querySelector("svg");
        const line = svg.querySelector("line[stroke-dasharray]");
        return Math.round(svg.getBoundingClientRect().right - line.getBoundingClientRect().right);
      };
      element.style.width = "260px";
      element.setAttribute("data-spending-chart-currency-value", "CHF");
      element.setAttribute("data-spending-chart-data-value", JSON.stringify({ days: 30, current: [{ day: 1, value: 1000000, date_formatted: "1" }, { day: 30, value: 150000000, date_formatted: "30" }], comparisons: [] }));
      document.dispatchEvent(new Event("turbo:load"));
      // Let the new size be seen as the drawn one before changing it.
      setTimeout(() => {
        const drawn = column();
        // Runs after the chart's own observer in the same frame, so the
        // stretch is measured before the settle timer can redraw it.
        new ResizeObserver((_, observer) => {
          if (element.clientWidth !== 390) return;
          observer.disconnect();
          const svg = element.querySelector("svg");
          done({ drawn, stretched: column(), isStretched: svg.hasAttribute("preserveAspectRatio") });
        }).observe(element);
        element.style.width = "390px";
      }, 300);
    JS

    assert widths["isStretched"], "the chart redrew before it could be measured: #{widths.inspect}"
    assert_operator widths["drawn"], :>, 68, "expected a column wider than a quarter of the chart: #{widths.inspect}"
    assert_in_delta widths["drawn"], widths["stretched"], 1
  end

  test "a chart too narrow for its amounts draws nothing rather than a broken plot" do
    visit root_path
    chart = "#main [data-controller~='spending-chart']"
    assert_selector "#{chart} svg"

    page.execute_script(<<~JS, chart)
      const element = document.querySelector(arguments[0]);
      element.style.width = "60px";
      element.setAttribute("data-spending-chart-currency-value", "CHF");
      element.setAttribute("data-spending-chart-data-value", JSON.stringify({ days: 30, current: [{ day: 30, value: 150000000, date_formatted: "30" }], comparisons: [] }));
      document.dispatchEvent(new Event("turbo:load"));
    JS

    assert_no_selector "#{chart} svg"
  end

  # Columns and tick spacing are measured in whatever font is loaded at the time.
  test "dashboard charts draw again when a web font finishes loading late" do
    visit root_path

    %w[spending-chart bar-chart].each do |controller|
      assert_redraws_when_a_font_loads "#main [data-controller~='#{controller}']"
    end
  end

  private
    def assert_redraws_when_a_font_loads(chart)
      assert_selector "#{chart} svg"
      page.evaluate_async_script("document.fonts.ready.then(() => arguments[0]())")
      page.execute_script(<<~JS, chart)
        document.querySelector(arguments[0] + " svg").setAttribute("data-drawn-before-font", "");
        document.fonts.dispatchEvent(new Event("loadingdone"));
      JS

      assert_no_selector "#{chart} svg[data-drawn-before-font]"
      assert_selector "#{chart} svg"
    end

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
