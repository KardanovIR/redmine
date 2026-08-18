class AddTokensNameAndExpiresOn < ActiveRecord::Migration[7.2]
  def change
    change_table :tokens, :bulk => true do |t|
      t.string :name, :limit => 255
      t.date :expires_on
    end
  end
end
