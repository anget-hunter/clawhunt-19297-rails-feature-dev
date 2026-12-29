Rails.application.routes.draw do
  root to: redirect("/stocks", status: 302)

  resources :stocks, only: [:index]
end
