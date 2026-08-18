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

require_relative '../test_helper'

class TokenTest < ActiveSupport::TestCase
  def setup
    User.current = nil
  end

  def test_create
    token = Token.new
    token.save
    assert_equal 40, token.value.length
    assert !token.expired?
  end

  def test_create_should_remove_existing_tokens
    user = User.find(1)
    t1 = Token.create(:user => user, :action => 'register')
    t2 = Token.create(:user => user, :action => 'register')
    assert_not_equal t1.value, t2.value
    assert !Token.exists?(t1.id)
    assert  Token.exists?(t2.id)
  end

  def test_create_session_or_autologin_token_should_keep_last_10_tokens
    Token.delete_all
    user = User.find(1)

    ["autologin", "session"].each do |action|
      assert_difference 'Token.count', 10 do
        10.times {Token.create!(:user => user, :action => action)}
      end

      assert_no_difference 'Token.count' do
        Token.create!(:user => user, :action => action)
      end
    end
  end

  def test_destroy_expired_should_not_destroy_session_feeds_and_api_tokens
    Token.delete_all

    Token.create!(:user_id => 1, :action => 'api', :created_on => 7.days.ago)
    Token.create!(:user_id => 1, :action => 'feeds', :created_on => 7.days.ago)
    Token.create!(:user_id => 1, :action => 'session', :created_on => 7.days.ago)

    assert_no_difference 'Token.count' do
      assert_equal 0, Token.destroy_expired
    end
  end

  def test_destroy_expired_should_destroy_expired_tokens
    Token.delete_all

    # Expiration of autologin tokens is determined by Setting.autologin
    Setting.autologin = "7"
    Token.create!(:user_id => 2, :action => 'autologin', :created_on => 3.weeks.ago)
    Token.create!(:user_id => 3, :action => 'autologin', :created_on => 3.days.ago)

    # Expiration of register and recovery tokens is determined by Token.validity_time
    Token.create!(:user_id => 1, :action => 'register', :created_on => 7.days.ago)
    Token.create!(:user_id => 3, :action => 'register', :created_on => 7.hours.ago)

    Token.create!(:user_id => 2, :action => 'recovery', :created_on => 3.days.ago)
    Token.create!(:user_id => 3, :action => 'recovery', :created_on => 3.hours.ago)

    # Expiration of tokens with unknown action is determined by Token.validity_time
    Token.create!(:user_id => 2, :action => 'unknown_action', :created_on => 2.days.ago)
    Token.create!(:user_id => 3, :action => 'unknown_action', :created_on => 2.hours.ago)

    assert_difference 'Token.count', -4 do
      assert_equal 4, Token.destroy_expired
    end
  end

  def test_find_active_user_should_return_user
    token = Token.create!(:user_id => 1, :action => 'api')
    assert_equal User.find(1), Token.find_active_user('api', token.value)
  end

  def test_find_active_user_should_return_nil_for_locked_user
    token = Token.create!(:user_id => 1, :action => 'api')
    User.find(1).lock!
    assert_nil Token.find_active_user('api', token.value)
  end

  def test_find_user_should_return_user
    token = Token.create!(:user_id => 1, :action => 'api')
    assert_equal User.find(1), Token.find_user('api', token.value)
  end

  def test_find_user_should_return_locked_user
    token = Token.create!(:user_id => 1, :action => 'api')
    User.find(1).lock!
    assert_equal User.find(1), Token.find_user('api', token.value)
  end

  def test_find_token_should_return_the_token
    token = Token.create!(:user_id => 1, :action => 'api')
    assert_equal token, Token.find_token('api', token.value)
  end

  def test_find_token_should_return_the_token_with_validity
    token = Token.create!(:user_id => 1, :action => 'api', :created_on => 1.hour.ago)
    assert_equal token, Token.find_token('api', token.value, 1)
  end

  def test_find_token_should_return_nil_with_wrong_action
    token = Token.create!(:user_id => 1, :action => 'feeds')
    assert_nil Token.find_token('api', token.value)
  end

  def test_find_token_should_return_nil_without_user
    token = Token.create!(:user_id => 999, :action => 'api')
    assert_nil Token.find_token('api', token.value)
  end

  def test_find_token_should_return_nil_with_validity_expired
    token = Token.create!(:user_id => 999, :action => 'api', :created_on => 2.days.ago)
    assert_nil Token.find_token('api', token.value, 1)
  end

  def test_create_pat_should_store_digest_and_expose_plain_value_once
    token = generate_pat
    assert_equal 40, token.plain_value.length
    assert_equal 64, token.value.length
    assert_equal Token.hash_value(token.plain_value), token.value
    assert_nil Token.find(token.id).plain_value
  end

  def test_create_pat_should_require_name_and_expires_on
    token = Token.new(:user_id => 1, :action => 'pat')
    assert !token.save
    assert token.errors[:name].any?
    assert token.errors[:expires_on].any?
  end

  def test_create_pat_should_reject_name_longer_than_255
    token = Token.new(:user_id => 1, :action => 'pat', :name => 'x' * 256,
                      :expires_on => 1.month.from_now.to_date)
    assert !token.save
    assert token.errors[:name].any?
  end

  def test_create_pat_should_reject_current_or_past_expires_on
    [Date.current, Date.yesterday].each do |date|
      token = Token.new(:user_id => 1, :action => 'pat', :name => 'Test', :expires_on => date)
      assert !token.save
      assert token.errors[:expires_on].any?
    end
  end

  def test_create_pat_should_validate_value_uniqueness
    token = generate_pat
    duplicate = Token.new(:user_id => 1, :action => 'pat', :name => 'Other',
                          :expires_on => 1.month.from_now.to_date, :value => token.value)
    assert !duplicate.save
    assert duplicate.errors[:value].any?
  end

  def test_create_pat_should_not_delete_previous_pats
    user = User.find(1)
    assert_difference 'Token.count', 11 do
      11.times {|i| generate_pat(:user => user, :name => "Token #{i}")}
    end
  end

  def test_find_token_should_find_pat_by_plain_value
    token = generate_pat
    assert_equal token, Token.find_token('pat', token.plain_value)
  end

  def test_find_token_should_not_find_pat_by_stored_digest
    token = generate_pat
    assert_nil Token.find_token('pat', token.value)
  end

  def test_pat_should_be_valid_through_its_expiration_date
    token = generate_pat
    token.update_column(:expires_on, Date.current)
    assert !token.reload.expired?
    assert_equal token, Token.find_active_token('pat', token.plain_value)

    token.update_column(:expires_on, Date.yesterday)
    assert token.reload.expired?
    assert_nil Token.find_active_token('pat', token.plain_value)
  end

  def test_find_active_token_should_return_the_token
    token = generate_pat
    assert_equal token, Token.find_active_token('pat', token.plain_value)
  end

  def test_find_active_token_should_return_nil_and_not_record_usage_for_locked_user
    token = generate_pat
    token.update_column(:updated_on, 10.minutes.ago)
    last_used = token.reload.updated_on
    User.find(1).lock!

    assert_nil Token.find_active_token('pat', token.plain_value)
    assert_equal last_used, token.reload.updated_on
  end

  def test_find_active_token_should_record_usage_at_most_once_per_minute
    token = generate_pat
    token.update_column(:updated_on, 10.minutes.ago)

    Token.find_active_token('pat', token.plain_value)
    first_usage = token.reload.updated_on
    assert first_usage > 1.minute.ago

    Token.find_active_token('pat', token.plain_value)
    assert_equal first_usage, token.reload.updated_on
  end

  def test_find_active_token_should_record_the_first_use_within_the_first_minute
    token = generate_pat
    assert_equal token.created_on, token.updated_on

    Token.find_active_token('pat', token.plain_value)
    assert token.reload.updated_on > token.created_on
  end

  def test_pat_scopes_writer_should_normalize_arrays
    token = generate_pat(:scopes => ['view_issues', '', 'admin'])
    assert_equal 'view_issues admin', token.scopes
    assert_equal [:view_issues, :admin], token.scope_list
    assert token.scoped?
  end

  def test_pat_without_scopes_should_be_unscoped
    token = generate_pat
    assert !token.scoped?
    assert_equal [], token.scope_list
  end

  def test_create_pat_should_reject_unknown_scope_names
    token = Token.new(:user_id => 1, :action => 'pat', :name => 'Test',
                      :expires_on => 1.month.from_now.to_date,
                      :scopes => ['view_issues', 'bogus_scope'])
    assert !token.save
    assert token.errors[:scopes].any?
  end

  def test_create_pat_should_accept_admin_and_permission_scope_names
    token = generate_pat(:scopes => ['admin', 'view_issues', 'log_time'])
    assert_equal [:admin, :view_issues, :log_time], token.scope_list
  end

  def test_destroy_expired_should_destroy_pats_past_their_expiration_date
    Token.delete_all
    valid_pat = generate_pat(:user_id => 1)
    current_pat = generate_pat(:user_id => 2)
    current_pat.update_column(:expires_on, Date.current)
    expired_pat = generate_pat(:user_id => 3)
    expired_pat.update_column(:expires_on, Date.yesterday)

    assert_difference 'Token.count', -1 do
      assert_equal 1, Token.destroy_expired
    end
    assert Token.exists?(valid_pat.id)
    assert Token.exists?(current_pat.id)
    assert !Token.exists?(expired_pat.id)
  end

  private

  def generate_pat(attributes={})
    Token.create!({:user_id => 1, :action => 'pat', :name => 'Test',
                   :expires_on => 1.month.from_now.to_date}.merge(attributes))
  end
end
