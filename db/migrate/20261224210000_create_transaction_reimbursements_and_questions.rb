class CreateTransactionReimbursementsAndQuestions < ActiveRecord::Migration[8.1]
  def change
    create_table :transaction_reimbursements, id: :uuid do |t|
      t.references :transaction, null: false, type: :uuid, index: { unique: true }, foreign_key: { on_delete: :cascade }
      t.string :owed_by
      t.date :reimbursed_on
      t.timestamps
    end

    create_table :transaction_questions, id: :uuid do |t|
      t.references :transaction, null: false, type: :uuid, foreign_key: { on_delete: :cascade }
      t.references :asked_by, type: :uuid, foreign_key: { to_table: :users, on_delete: :nullify }
      t.text :question, null: false
      t.text :answer
      t.datetime :answered_at
      t.timestamps
    end

    add_index :transaction_questions, :transaction_id, where: "answered_at IS NULL", name: "index_transaction_questions_open"
  end
end
