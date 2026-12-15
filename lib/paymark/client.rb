# frozen_string_literal: true

module Paymark
  class Client
    DATE_FORMAT = "%Y-%m-%dT%H:%M:%S"

    attr_accessor :url, :headers

    def initialize(options = {})
      site = options.delete(:test)
      @url = "https://#{site.present? ? site : :secure}.paymarkclick.co.nz/api"
      @headers = options.delete(:headers) || {}
      @options = options
    end

    def client
      @conn ||= Faraday.new(url: @url) do |faraday|
        unless ENV["RACK_ENV"] == "test" || ENV["RAILS_ENV"] == "test"
          faraday.response :logger, ::Logger.new(STDOUT),
                           bodies: (ENV["HTTP_LOG_BODIES"] == "true")
        end

        faraday.headers = @headers
        faraday.request :authorization, :basic, @options[:username], @options[:password]
        faraday.request :url_encoded

        faraday.response :json, content_type: /\bjson$/
        faraday.response :xml, content_type: /\bxml$/

        # Adapter must be the last handler registered in the block under Faraday 2.
        faraday.adapter Faraday.default_adapter # make requests with Net::HTTP
      end
      @conn
    end

    def get_payment_url(amount_in_dollars, transaction_id, particular, args = {})
      options = @options.merge(args)

      query_params = {
        username: options[:username],
        password: options[:password],
        cmd: options[:cmd],
        account_id: options[:account_id],
        amount: amount_in_dollars,
        reference: transaction_id,
        particular: particular[0..40],
        return_url: options[:return_url],
        notification_url: options[:notification_url],
        store_card_without_input: options[:save_card] == true ? 1 : 0
      }

      response = client.post("webpayments/paymentservice/rest/WPRequest", query_params)

      if response.status == 200
        response.body["string"]
      else
        body = response.body
        raise Paymark::Error, body.dig("error", "errormessage") if body.is_a? Hash

        raise Paymark::Error, "#{response.status} Server Error"
      end
    end

    def get_result(result_id)
      # https://secure.paymarkclick.co.nz/api/webpayments/paymentservice/rest/QueryDirectPostResultByResultId

      query_params = {
        username: @options[:username],
        password: @options[:password],
        account_id: @options[:account_id],
        result_id: result_id
      }
      response = client.get("webpayments/paymentservice/rest/QueryDirectPostResultByResultId", query_params)

      if response.status == 200
        TransactionResult.new(response.body["DirectPostResult"])
      elsif response.body.is_a? Hash
        raise Paymark::Error, Exception.new(response.body.dig("error", "errormessage"))
      else
        raise Paymark::Error, response.body || "HTTP #{response.status}"
      end
    end

    # https://secure.paymarkclick.co.nz/api/transaction/search/{transactionId}
    def get_transaction_by_id(txn_id)
      attributes = get_xml("transaction/search/#{txn_id}").values.first
      raise Paymark::Error, "Transaction not found" if attributes.blank?

      CreditCardTransaction.new(attributes)
    end

    # https://secure.paymarkclick.co.nz/api/transaction/search{?startDate,endDate,reference,particular,clientAccountId}
    def get_transaction_by_reference(start_date, end_date, reference: nil, particular: nil, client_account_id: nil)
      query_params = {
        startDate: Time.parse(start_date.to_s).strftime(DATE_FORMAT),
        endDate: Time.parse(end_date.to_s).strftime(DATE_FORMAT),
        reference: reference,
        particular: particular&.slice(0..40),
        clientAccountId: client_account_id
      }.compact

      root = get_xml("transaction/search", query_params).values.first
      results = root.is_a?(Hash) ? root.values.find { |value| value.is_a?(Hash) || value.is_a?(Array) } : root
      attributes = results.is_a?(Array) ? results.first : results
      raise Paymark::Error, "Transaction not found" if attributes.blank?

      CreditCardTransaction.new(attributes)
    end

    def purchase(card_token, amount_in_dollars, transaction_id, particular, args = {})
      options = @options.merge(args)

      query_params = {
        # username: options[:username],
        # password: options[:password],
        accountId: options[:account_id],
        amount: amount_in_dollars,
        reference: transaction_id,
        particular: particular[0..40]
      }

      response = client.post("transaction/purchase/#{card_token}", query_params)
      if response.status == 200
        CreditCardTransaction.new(response.body)
      else
        body = response.body
        raise Paymark::Error, body.dig("message") if body.is_a? Hash

        raise Paymark::Error, "#{response.status} Server Error"
        # {"code":5000,"message":"Payment Account ID is invalid"}
      end
    end

    private

    def get_xml(path, params = {})
      response = client.get(path, params, { "Accept" => "application/xml" })

      if response.status == 200
        response.body.is_a?(Hash) ? response.body : {}
      elsif response.body.is_a? Hash
        raise Paymark::Error, response.body.dig("Error", "Message")
      else
        raise Paymark::Error, response.body || "HTTP #{response.status}"
      end
    end
  end
end
