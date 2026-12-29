# Writes the qbXML requests Sure sends to QuickBooks Desktop. QuickBooks refuses
# elements that are out of order, so keep them as they are.
module QuickbooksItem::Desktop::Qbxml
  VERSION = 13
  HEADER = %(<?xml version="1.0" encoding="utf-8"?><?qbxml version="#{VERSION}.0"?>).freeze
  MEMO_LIMIT = 4095
  # A search is read this many transactions at a time, so that no answer is too
  # big to take.
  PAGE_SIZE = 500
  # Journal entries come with their lines.
  JOURNAL_PAGE_SIZE = 100
  # The clock of the QuickBooks computer may differ from Sure's.
  CLOCK_MARGIN = 7.days

  # One per application, the same in every Sure installation.
  OWNER_ID = "{7B1D0C52-6E0F-4B0B-9C4E-2F5A8D3E61A7}".freeze

  class << self
    def host_query
      message_set { |xml| xml.HostQueryRq }
    end

    # What the Web Connector passes on by itself at the start of a run, for when
    # it did not, or left out the stamp of this connection.
    def company_query
      message_set do |xml|
        xml.HostQueryRq
        xml.CompanyQueryRq { xml.OwnerID OWNER_ID }
        xml.PreferencesQueryRq
      end
    end

    def currency_query(name)
      message_set { |xml| xml.CurrencyQueryRq { xml.FullName text(name) } }
    end

    def account_query(full_names)
      message_set { |xml| xml.AccountQueryRq { full_names.each { |name| xml.FullName name } } }
    end

    def account_add(name:, type:, parent_id: nil)
      message_set do |xml|
        xml.AccountAddRq do
          xml.AccountAdd do
            xml.Name name
            reference(xml, :ParentRef, parent_id) if parent_id
            xml.AccountType type
          end
        end
      end
    end

    # One posting to a message set, named by its request_id: sent again, QuickBooks
    # repeats its answer instead of storing the posting twice.
    #
    # @param answered_request_id [String, nil] an earlier posting that is settled,
    #   so QuickBooks can drop what it remembers about it
    def posting(posting, account:, counter:, answered_request_id: nil)
      type = transaction_type(posting, account, counter)
      ids = { newMessageSetID: posting.request_id, oldMessageSetID: answered_request_id }.compact

      message_set(**ids) do |xml|
        xml.public_send(:"#{type}AddRq", requestID: posting.request_id) do
          xml.public_send(:"#{type}Add") { write_transaction(xml, type, posting, account.remote_id, counter.remote_id) }
        end
      end
    end

    # A page of the transactions of a posting's kind, to look for its #tag: those
    # around its day, or, with `changed`, those entered or changed since the
    # posting was made, which finds it whatever date it was moved to. Not narrowed
    # to the account: a filter that leaves out too much would have the posting
    # sent again.
    #
    # @param iterator_id [String, nil] given by the page before
    def posting_query(posting, changed: false, iterator_id: nil)
      type = type_in(posting.request_body)
      paging = iterator_id ? { iterator: "Continue", iteratorID: iterator_id } : { iterator: "Start" }
      message_set do |xml|
        xml.public_send(:"#{type}QueryRq", requestID: posting.request_id, **paging) do
          xml.MaxReturned(type == "JournalEntry" ? JOURNAL_PAGE_SIZE : PAGE_SIZE)
          if changed
            xml.ModifiedDateRangeFilter { xml.FromModifiedDate((posting.created_at - CLOCK_MARGIN).to_date.iso8601) }
          else
            xml.TxnDateRangeFilter do
              xml.FromTxnDate((posting.date - 31).iso8601)
              xml.ToTxnDate((posting.date + 31).iso8601)
            end
          end
          # A journal entry has its memos on its lines only.
          xml.IncludeLineItems true if type == "JournalEntry"
        end
      end
    end

    # The transaction type a request asks QuickBooks to add.
    def type_in(request)
      request[/<(\w+)AddRq\b/, 1]
    end

    # Ends every memo, so a posting can be found in QuickBooks even after it has
    # forgotten the message set.
    def tag(posting)
      "[Sure #{posting.request_id}]"
    end

    # QuickBooks Desktop stores neither control characters nor ones beyond the
    # basic plane, such as emoji.
    def text(value)
      value.to_s.scrub("").gsub(/[^\u0020-\uD7FF\uE000-\uFFFD]/, " ").squish
    end

    private
      def message_set(**ids)
        document = Nokogiri::XML::Builder.new do |xml|
          xml.QBXML { xml.QBXMLMsgsRq(onError: "stopOnError", **ids) { yield xml } }
        end.doc
        # ASCII turns every other character into a numeric reference, which means the
        # same in whatever encoding QuickBooks reads.
        HEADER + document.root.to_xml(encoding: "US-ASCII", save_with: Nokogiri::XML::Node::SaveOptions::AS_XML |
          Nokogiri::XML::Node::SaveOptions::NO_DECLARATION | Nokogiri::XML::Node::SaveOptions::NO_EMPTY_TAGS)
      end

      # QuickBooks transfers money between bank accounts only.
      def transaction_type(posting, account, counter)
        case posting.kind
        when "expense" then "Check"
        when "deposit" then "Deposit"
        when "charge" then "CreditCardCharge"
        when "card_credit" then "CreditCardCredit"
        when "transfer" then account.bank? && counter.bank? ? "Transfer" : "JournalEntry"
        end
      end

      def write_transaction(xml, type, posting, account_id, counter_id)
        date = posting.date.iso8601
        amount = format("%.2f", posting.amount)
        memo = memo_for(posting)

        case type
        when "Check"
          reference(xml, :AccountRef, account_id)
          # Left out, QuickBooks would use up the next check number.
          xml.RefNumber ""
          xml.TxnDate date
          xml.Memo memo
          line(xml, :ExpenseLineAdd, counter_id, amount, memo)
        when "CreditCardCharge", "CreditCardCredit"
          reference(xml, :AccountRef, account_id)
          xml.TxnDate date
          xml.Memo memo
          line(xml, :ExpenseLineAdd, counter_id, amount, memo)
        when "Deposit"
          xml.TxnDate date
          reference(xml, :DepositToAccountRef, account_id)
          xml.Memo memo
          xml.DepositLineAdd do
            reference(xml, :AccountRef, counter_id)
            xml.Memo memo
            xml.Amount amount
          end
        when "Transfer"
          xml.TxnDate date
          reference(xml, :TransferFromAccountRef, account_id)
          reference(xml, :TransferToAccountRef, counter_id)
          xml.Amount amount
          xml.Memo memo
        when "JournalEntry"
          xml.TxnDate date
          line(xml, :JournalDebitLine, counter_id, amount, memo)
          line(xml, :JournalCreditLine, account_id, amount, memo)
        end
      end

      def line(xml, name, account_id, amount, memo)
        xml.public_send(name) do
          reference(xml, :AccountRef, account_id)
          xml.Amount amount
          xml.Memo memo
        end
      end

      def reference(xml, name, list_id)
        xml.public_send(name) { xml.ListID list_id }
      end

      # The payee goes in the memo: as a payee, QuickBooks accepts only names that
      # are already on its lists.
      def memo_for(posting)
        [ posting.payee, posting.memo ].map { |part| text(part) }.compact_blank.uniq(&:downcase).join(" - ")
          .then { |memo| [ memo.first(MEMO_LIMIT - tag(posting).length - 1).rstrip, tag(posting) ].compact_blank.join(" ") }
      end
  end
end
