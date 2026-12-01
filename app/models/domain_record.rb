# Cached RDAP registration dates.
class DomainRecord < ApplicationRecord
  validates :domain, presence: true, uniqueness: true
end
