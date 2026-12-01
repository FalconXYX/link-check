class ApplicationController < ActionController::API
  private

  def bearer_token = request.authorization.to_s[/\ABearer (.+)\z/, 1]
end
