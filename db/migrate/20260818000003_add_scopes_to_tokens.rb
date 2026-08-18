class AddScopesToTokens < ActiveRecord::Migration[7.2]
  def change
    add_column :tokens, :scopes, :text
  end
end
