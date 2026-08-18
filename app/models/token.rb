# frozen_string_literal: true

# Redmine - project management software
# Copyright (C) 2006-  Jean-Philippe Lang
#
# This program is free software; you can redistribute it and/or
# modify it under the terms of the GNU General Public License
# as published by the Free Software Foundation; either version 2
# of the License, or (at your option) any later version.
#
# This program is distributed in the hope that it will be useful,
# but WITHOUT ANY WARRANTY; without even the implied warranty of
# MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
# GNU General Public License for more details.
#
# You should have received a copy of the GNU General Public License
# along with this program; if not, write to the Free Software
# Foundation, Inc., 51 Franklin Street, Fifth Floor, Boston, MA  02110-1301, USA.

class Token < ApplicationRecord
  belongs_to :user
  validates_uniqueness_of :value, :case_sensitive => true
  validates_presence_of :name, :expires_on, :if => lambda {|token| token.action == 'pat'}
  validates_length_of :name, :maximum => 255
  validate :validate_expires_on_in_future, :on => :create
  validate :validate_scopes, :on => :create

  before_create :delete_previous_tokens, :generate_new_token

  cattr_accessor :validity_time
  self.validity_time = 1.day

  # Plain value of a hashed token, only available on the instance that
  # generated it
  attr_reader :plain_value

  class << self
    attr_reader :actions

    def add_action(name, options)
      options.assert_valid_keys(:max_instances, :validity_time, :hashed)
      @actions ||= {}
      @actions[name.to_s] = options
    end
  end

  add_action :api,       max_instances: 1,  validity_time: nil
  add_action :autologin, max_instances: 10, validity_time: Proc.new {Setting.autologin.to_i.days}
  add_action :feeds,     max_instances: 1,  validity_time: nil
  # Personal access tokens: not limited in number (max_instances nil skips
  # the cleanup of previous tokens), hashed storage, per-token expiration
  # date instead of a validity time
  add_action :pat,       max_instances: nil, validity_time: nil, hashed: true
  add_action :recovery,  max_instances: 1,  validity_time: Proc.new {Token.validity_time}
  add_action :register,  max_instances: 1,  validity_time: Proc.new {Token.validity_time}
  add_action :session,   max_instances: 10, validity_time: nil
  add_action :twofa_backup_code, max_instances: 10, validity_time: nil

  def generate_new_token
    if hashed?
      @plain_value = Token.generate_token_value
      self.value = Token.hash_value(@plain_value)
    else
      self.value = Token.generate_token_value
    end
  end

  # Return true if token has expired
  def expired?
    return true if expires_on.present? && expires_on < Date.current

    validity_time = self.class.invalid_when_created_before(action)
    validity_time.present? && created_on < validity_time
  end

  def max_instances
    Token.actions.has_key?(action) ? Token.actions[action][:max_instances] : 1
  end

  def hashed?
    Token.hashed_action?(action)
  end

  # Accepts scope names as an array (checkbox params) or a
  # space-separated string, stored space-separated like Doorkeeper does
  def scopes=(arg)
    arg = arg.reject(&:blank?).join(' ') if arg.is_a?(Array)
    super
  end

  # Scope names as symbols; empty for an unscoped token
  def scope_list
    scopes.to_s.split.map(&:to_sym)
  end

  # An unscoped token carries the full permissions of its user
  def scoped?
    scope_list.any?
  end

  # Records that the token was used, at most once per minute so that a
  # request does not systematically issue a write. The first use is
  # always recorded: until then updated_on still equals created_on, and
  # skipping it would leave the token reported as never used. The value
  # written is kept at least one second after created_on so that it
  # remains distinguishable on databases with second-precision timestamps
  def update_last_used
    if updated_on.nil? || updated_on == created_on || updated_on < 1.minute.ago
      update_columns(:updated_on => [Time.current, created_on + 1.second].max)
    end
  end

  def self.hashed_action?(action)
    action = action.to_s
    actions.has_key?(action) && actions[action][:hashed].present?
  end

  def self.hash_value(value)
    Digest::SHA256.hexdigest(value.to_s)
  end

  def self.invalid_when_created_before(action = nil)
    if Token.actions.has_key?(action)
      validity_time = Token.actions[action][:validity_time]
      validity_time = validity_time.call(action) if validity_time.respond_to? :call
    else
      validity_time = self.validity_time
    end

    if validity_time
      Time.now - validity_time
    end
  end

  # Delete all expired tokens
  def self.destroy_expired
    t = Token.arel_table

    # Unknown actions have default validity_time
    condition = t[:action].not_in(self.actions.keys).and(t[:created_on].lt(invalid_when_created_before))

    self.actions.each_key do |action|
      validity_time = invalid_when_created_before(action)

      # Do not delete tokens, which don't become invalid
      next if validity_time.nil?

      condition = condition.or(
        t[:action].eq(action).and(t[:created_on].lt(validity_time))
      )
    end

    # Tokens carrying their own expiration date are valid through that date
    condition = condition.or(
      t[:expires_on].not_eq(nil).and(t[:expires_on].lt(Date.current))
    )

    Token.where(condition).delete_all
  end

  # Returns the token for action and key if the key resolves, the token
  # has not passed its expiration date and its owner is an active user.
  # A successful lookup is recorded as token usage.
  def self.find_active_token(action, key, validity_days=nil)
    token = find_token(action, key, validity_days)
    return unless token
    return if token.expires_on.present? && token.expires_on < Date.current
    return unless token.user.active?

    token.update_last_used
    token
  end

  # Returns the active user who owns the key for the given action
  def self.find_active_user(action, key, validity_days=nil)
    find_active_token(action, key, validity_days)&.user
  end

  # Returns the user who owns the key for the given action
  def self.find_user(action, key, validity_days=nil)
    token = find_token(action, key, validity_days)
    if token
      token.user
    end
  end

  # Returns the token for action and key with an optional
  # validity duration (in number of days)
  def self.find_token(action, key, validity_days=nil)
    action = action.to_s
    key = key.to_s
    return nil unless action.present? && /\A[a-z0-9]+\z/i.match?(key)

    # Hashed tokens are looked up by the digest of the presented key
    lookup_value = hashed_action?(action) ? hash_value(key) : key
    token = Token.find_by(:action => action, :value => lookup_value)
    return unless token
    return unless token.action == action
    return unless ActiveSupport::SecurityUtils.secure_compare(token.value.to_s, lookup_value)
    return unless token.user
    return unless validity_days.nil? || (token.created_on > validity_days.days.ago)

    token
  end

  def self.generate_token_value
    Redmine::Utils.random_hex(20)
  end

  private

  # A token carrying its own expiration date may not be created already
  # expired
  def validate_expires_on_in_future
    if action == 'pat' && expires_on.present? && expires_on <= Date.current
      errors.add :expires_on, :invalid
    end
  end

  # Scope names must come from the configured permissions, the same set
  # Doorkeeper registers as OAuth scopes
  def validate_scopes
    return unless action == 'pat' && scopes.present?

    valid_names = Redmine::AccessControl.permissions.map {|p| p.name.to_s} << 'admin'
    if (scope_list.map(&:to_s) - valid_names).any?
      errors.add :scopes, :invalid
    end
  end

  # Removes obsolete tokens (same user and action); actions registered
  # with max_instances nil are not limited
  def delete_previous_tokens
    if user && max_instances
      scope = Token.where(:user_id => user.id, :action => action)
      if max_instances > 1
        ids = scope.order(:updated_on => :desc).offset(max_instances - 1).ids
        if ids.any?
          Token.delete(ids)
        end
      else
        scope.delete_all
      end
    end
  end
end
