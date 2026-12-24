require "test_helper"

class BooksReadinessesControllerTest < ActionDispatch::IntegrationTest
  include EntriesTestHelper

  setup do
    sign_in users(:family_admin)
    @day = Date.new(2020, 3, 14)
  end

  test "shows a count for each check and a link to the uncategorized rows" do
    create_transaction(account: accounts(:depository), name: "Mystery", amount: 5, date: @day)

    get books_readiness_url(start_date: @day - 1, end_date: @day + 1)

    assert_response :success
    assert_select "#books_check_uncategorized", text: /1/
    assert_select "#books_check_uncategorized a[href*='transactions']"
    assert_select "#books_check_pending", text: /0/
  end

  test "says nothing needs settling when every check is clear" do
    get books_readiness_url(start_date: @day - 1, end_date: @day + 1)

    assert_response :success
    assert_select "#books_check_uncategorized a", false
    assert_includes response.body, I18n.t("books_readinesses.show.ready_title")
  end

  test "defaults to this year and ignores an unreadable date" do
    get books_readiness_url(start_date: "not-a-date")

    assert_response :success
  end

  test "an end date before the start date goes back to the default period" do
    get books_readiness_url(start_date: "2020-03-14", end_date: "2020-03-01")

    assert_redirected_to books_readiness_url
  end
end
