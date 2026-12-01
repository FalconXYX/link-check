Rails.application.routes.draw do
  # The extension, with the organization key.
  namespace :api do
    namespace :v1 do
      resources :checks, only: :create do
        post :override, on: :member
      end
      resource :config, only: :show, controller: "config"
    end
  end

  # The dashboard, with the admin's Supabase access token.
  namespace :admin do
    resource :organization, only: :create
    resource :settings, only: %i[show update]
  end

  # Vercel Cron, with CRON_SECRET.
  get "cron/daily" => "cron#daily"

  get "up" => "rails/health#show", as: :rails_health_check
end
