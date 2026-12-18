defmodule LiveMetrics.Repo.Migrations.CreateNodes do
  use Ecto.Migration

  # IoT nodes, identified by their MAC. A deactivated node (`active = false`) ignores its
  # data: every sensor of it is deactivated, including the ones it reports later.
  def change do
    create table("nodes", primary_key: false) do
      add :id, :binary_id, primary_key: true, autogenerate: true
      add :name, :string, unique: true
      add :mac, :string, unique: true
      add :description, :text
      timestamps(type: :timestamptz, default: fragment("now()"))
      add :active, :boolean, null: false, default: true
    end

    create unique_index("nodes", :name)
    create unique_index("nodes", :mac)
  end
end
