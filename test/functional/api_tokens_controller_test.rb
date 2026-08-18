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

class ApiTokensControllerTest < Redmine::ControllerTest
  def setup
    @request.session[:user_id] = 2
  end

  def test_index_should_list_own_tokens_only
    own = generate_pat(2, 'My integration')
    generate_pat(3, 'Someone elses token')

    get :index
    assert_response :success
    assert_select 'table.api-tokens' do
      assert_select 'td.name', :text => 'My integration'
      assert_select 'td.name', :count => 1
    end
    assert_select 'a[data-method=delete][href=?]', "/my/api_tokens/#{own.id}"
  end

  def test_index_should_show_expired_badge
    token = generate_pat(2, 'Old integration')
    token.update_column(:expires_on, Date.yesterday)

    get :index
    assert_response :success
    assert_select 'span.badge', :text => 'Expired'
  end

  def test_index_should_require_login
    @request.session[:user_id] = nil
    get :index
    assert_response :redirect
    assert_match %r{/login}, response.location
  end

  def test_create_should_show_plaintext_once_and_store_digest
    assert_difference 'Token.count', 1 do
      post :create, :params => {
        :token => {:name => 'CI server', :expires_on => 1.month.from_now.to_date.to_s}
      }
    end
    assert_response :success

    token = Token.order(:id => :desc).first
    assert_equal 'pat', token.action
    assert_equal 'CI server', token.name

    plaintext = css_select('.box pre').first.text.strip
    assert_equal 40, plaintext.length
    assert_equal Token.hash_value(plaintext), token.value
    assert_not_include token.value, response.body
    assert_equal 1, response.body.scan(plaintext).size
  end

  def test_create_response_should_not_be_cacheable
    post :create, :params => {
      :token => {:name => 'CI server', :expires_on => 1.month.from_now.to_date.to_s}
    }
    assert_response :success
    assert_include 'no-store', response.headers['Cache-Control'].to_s
  end

  def test_create_with_blank_name_should_show_validation_error
    assert_no_difference 'Token.count' do
      post :create, :params => {
        :token => {:name => '', :expires_on => 1.month.from_now.to_date.to_s}
      }
    end
    assert_response :success
    assert_select_error /Name cannot be blank/
  end

  def test_create_with_past_expires_on_should_show_validation_error
    assert_no_difference 'Token.count' do
      post :create, :params => {
        :token => {:name => 'CI server', :expires_on => Date.yesterday.to_s}
      }
    end
    assert_response :success
    assert_select_error /Expires is invalid/
  end

  def test_create_should_require_login
    @request.session[:user_id] = nil
    assert_no_difference 'Token.count' do
      post :create, :params => {
        :token => {:name => 'CI server', :expires_on => 1.month.from_now.to_date.to_s}
      }
    end
    assert_response :redirect
    assert_match %r{/login}, response.location
  end

  def test_create_with_api_format_should_be_refused
    assert_no_difference 'Token.count' do
      post :create, :params => {
        :token => {:name => 'CI server', :expires_on => 1.month.from_now.to_date.to_s},
        :format => 'json'
      }
    end
    assert_response :not_found
  end

  def test_create_with_any_non_html_format_should_be_refused
    %w(js xml csv pdf).each do |format|
      assert_no_difference 'Token.count' do
        post :create, :params => {
          :token => {:name => 'CI server', :expires_on => 1.month.from_now.to_date.to_s},
          :format => format
        }
      end
      assert_response :not_found
    end
  end

  def test_destroy_should_revoke_own_token
    token = generate_pat(2, 'My integration')

    assert_difference 'Token.count', -1 do
      delete :destroy, :params => {:id => token.id}
    end
    assert_redirected_to '/my/api_tokens'
    assert !Token.exists?(token.id)
  end

  def test_destroy_of_another_users_token_should_respond_with_404
    token = generate_pat(3, 'Someone elses token')

    assert_no_difference 'Token.count' do
      delete :destroy, :params => {:id => token.id}
    end
    assert_response :not_found
    assert Token.exists?(token.id)
  end

  def test_destroy_should_require_login
    token = generate_pat(2, 'My integration')
    @request.session[:user_id] = nil

    assert_no_difference 'Token.count' do
      delete :destroy, :params => {:id => token.id}
    end
    assert_response :redirect
    assert_match %r{/login}, response.location
  end

  private

  def generate_pat(user_id, name)
    Token.create!(:user_id => user_id, :action => 'pat', :name => name,
                  :expires_on => 1.month.from_now.to_date)
  end
end
