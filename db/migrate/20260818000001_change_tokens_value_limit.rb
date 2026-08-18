class ChangeTokensValueLimit < ActiveRecord::Migration[7.2]
  def up
    change_column :tokens, :value, :string, :limit => 64, :default => "", :null => false
  end

  def down
    # Hashed personal access token values do not fit in 40 characters
    Token.where(:action => 'pat').delete_all
    change_column :tokens, :value, :string, :limit => 40, :default => "", :null => false
  end
end
