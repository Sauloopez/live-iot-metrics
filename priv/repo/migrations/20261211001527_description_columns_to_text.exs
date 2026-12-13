defmodule LiveMetrics.Repo.Migrations.DescriptionColumnsToText do
  use Ecto.Migration

  # Descriptions hold free text (a recipe keeps its whole procedure): varchar(255) was too short
  @tables ~w(recipes areas nodes)a

  def up do
    for table <- @tables do
      alter table(table) do
        modify :description, :text
      end
    end
  end

  def down do
    for table <- @tables do
      alter table(table) do
        modify :description, :string
      end
    end
  end
end
