class Device < ApplicationRecord
  belongs_to :organization
  has_many :checks, dependent: :nullify

  validates :uid, presence: true, uniqueness: { scope: :organization_id }
end
