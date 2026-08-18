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

class ApiTokensController < ApplicationController
  self.main_menu = false

  before_action :deny_non_html_request
  before_action :require_login
  require_sudo_mode :create, :destroy

  def index
    @token ||= Token.new
    @pat_tokens = User.current.pat_tokens.order(:created_on, :id).to_a
  end

  def create
    # The response may carry the one-time plaintext of the token
    no_store

    token_params = params[:token] || {}
    token = Token.new(:user => User.current, :action => 'pat',
                      :name => token_params[:name],
                      :expires_on => token_params[:expires_on],
                      :scopes => token_params[:scopes] || [])
    if token.save
      @created_token = token
      flash.now[:notice] = l(:notice_api_token_created)
    else
      @token = token
    end
    index
    render :action => 'index'
  end

  def destroy
    token = User.current.pat_tokens.find_by(:id => params[:id])
    if token.nil?
      render_404
      return
    end

    token.destroy
    flash[:notice] = l(:notice_api_token_revoked)
    redirect_to my_api_tokens_path
  end

  private

  # Personal access tokens are managed through the web UI only: sudo mode
  # and CSRF protection do not apply to API-format requests, and any
  # non-HTML create would persist a token whose one-time plaintext is
  # never delivered. A */* accept header renders HTML and stays allowed
  def deny_non_html_request
    render_404 unless request.format.html? || request.format == '*/*'
  end
end
