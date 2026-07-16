defmodule Equuleus.SchemaTest do
  @moduledoc """
  Smoke tests for the migrations in priv/repo/migrations: every table in
  the data model exists, basic inserts succeed, and the sqlite_vec
  chunk_embeddings virtual table performs a KNN search.
  """
  # SQLite's Sandbox mode doesn't isolate concurrent transactions the way
  # Postgres does (see Equuleus.DataCase's moduledoc), so this runs serialized.
  use Equuleus.DataCase, async: false

  test "core tables accept inserts respecting foreign keys" do
    {1, [[company_id]]} =
      query(
        "INSERT INTO companies (cik, name, status, sync_state, inserted_at, updated_at) " <>
          "VALUES ('0000320193', 'Apple Inc.', 'active', 'idle', datetime('now'), datetime('now')) RETURNING id"
      )

    {1, [[filing_id]]} =
      query(
        "INSERT INTO filings (company_id, accession_number, form, inserted_at, updated_at) " <>
          "VALUES (#{company_id}, '0000320193-24-000001', '10-K', datetime('now'), datetime('now')) RETURNING id"
      )

    assert is_integer(filing_id)

    {1, [[document_id]]} =
      query(
        "INSERT INTO documents (source_type, source_id, company_id, content_hash, inserted_at, updated_at) " <>
          "VALUES ('filing', #{filing_id}, #{company_id}, 'abc123', datetime('now'), datetime('now')) RETURNING id"
      )

    {1, [[chunk_id]]} =
      query(
        "INSERT INTO chunks (document_id, position, text, inserted_at, updated_at) " <>
          "VALUES (#{document_id}, 0, 'Some filing text.', datetime('now'), datetime('now')) RETURNING id"
      )

    assert is_integer(chunk_id)

    {1, [[conversation_id]]} =
      query(
        "INSERT INTO conversations (backend, model, inserted_at, updated_at) " <>
          "VALUES ('anthropic', 'claude-opus-4-8', datetime('now'), datetime('now')) RETURNING id"
      )

    {1, [[message_id]]} =
      query(
        "INSERT INTO messages (conversation_id, role, content, inserted_at, updated_at) " <>
          "VALUES (#{conversation_id}, 'user', 'What was NVDA revenue?', datetime('now'), datetime('now')) RETURNING id"
      )

    assert is_integer(message_id)

    {1, [[attachment_id]]} =
      query(
        "INSERT INTO message_attachments (message_id, document_id, filename, inserted_at, updated_at) " <>
          "VALUES (#{message_id}, #{document_id}, 'notes.pdf', datetime('now'), datetime('now')) RETURNING id"
      )

    assert is_integer(attachment_id)
  end

  test "financial_facts rejects duplicate facts for the same period/tag/filing" do
    {1, [[company_id]]} =
      query(
        "INSERT INTO companies (cik, name, status, sync_state, inserted_at, updated_at) " <>
          "VALUES ('0001045810', 'NVIDIA Corp', 'active', 'idle', datetime('now'), datetime('now')) RETURNING id"
      )

    insert_fact = fn ->
      query(
        "INSERT INTO financial_facts " <>
          "(company_id, taxonomy, tag, unit, value, end_date, fiscal_period, accession_number, inserted_at, updated_at) " <>
          "VALUES (#{company_id}, 'us-gaap', 'Revenues', 'USD', 1000, '2026-01-25', 'FY', '0001045810-26-000001', datetime('now'), datetime('now'))"
      )
    end

    assert {1, nil} = insert_fact.()
    assert {:error, %Exqlite.Error{message: message}} = insert_fact.()
    assert message =~ "UNIQUE constraint failed"
  end

  test "materials and message-less documents can be created independently" do
    assert {1, [[material_id]]} =
             query(
               "INSERT INTO materials (kind, title, status, inserted_at, updated_at) " <>
                 "VALUES ('book', 'The Intelligent Investor', 'pending', datetime('now'), datetime('now')) RETURNING id"
             )

    assert is_integer(material_id)

    assert {1, [[document_id]]} =
             query(
               "INSERT INTO documents (source_type, source_id, content_hash, inserted_at, updated_at) " <>
                 "VALUES ('material', #{material_id}, 'material-hash-1', datetime('now'), datetime('now')) RETURNING id"
             )

    assert is_integer(document_id)
  end

  test "documents unique key is scoped to source_type, source_id, and content_hash" do
    hash = "shared-content-hash"

    assert {1, nil} =
             query(
               "INSERT INTO documents (source_type, source_id, content_hash, inserted_at, updated_at) " <>
                 "VALUES ('material', 1, '#{hash}', datetime('now'), datetime('now'))"
             )

    # Same text under a different source is allowed.
    assert {1, nil} =
             query(
               "INSERT INTO documents (source_type, source_id, content_hash, inserted_at, updated_at) " <>
                 "VALUES ('chat_upload', 1, '#{hash}', datetime('now'), datetime('now'))"
             )

    # Same source + hash is rejected.
    assert {:error, %Exqlite.Error{message: message}} =
             query(
               "INSERT INTO documents (source_type, source_id, content_hash, inserted_at, updated_at) " <>
                 "VALUES ('material', 1, '#{hash}', datetime('now'), datetime('now'))"
             )

    assert message =~ "UNIQUE constraint failed"
  end

  test "chunk_embeddings vec0 virtual table stores vectors and answers KNN search" do
    document_id = insert_document!()
    chunk_a = insert_chunk!(document_id, 0)
    chunk_b = insert_chunk!(document_id, 1)

    vector_a = List.duplicate(0.0, 767) ++ [1.0]
    vector_b = List.duplicate(1.0, 768)

    insert_embedding!(chunk_a, vector_a)
    insert_embedding!(chunk_b, vector_b)

    query_vector = Jason.encode!(vector_a)

    {:ok, %{rows: rows}} =
      Ecto.Adapters.SQL.query(
        Repo,
        "SELECT chunk_id FROM chunk_embeddings WHERE embedding MATCH ?1 AND k = 1 ORDER BY distance",
        [query_vector]
      )

    assert [[^chunk_a]] = rows
  end

  defp insert_document! do
    {1, [[document_id]]} =
      query(
        "INSERT INTO documents (source_type, source_id, content_hash, inserted_at, updated_at) " <>
          "VALUES ('material', 1, 'hash-#{System.unique_integer([:positive])}', datetime('now'), datetime('now')) RETURNING id"
      )

    document_id
  end

  defp insert_chunk!(document_id, position) do
    {1, [[chunk_id]]} =
      query(
        "INSERT INTO chunks (document_id, position, text, inserted_at, updated_at) " <>
          "VALUES (#{document_id}, #{position}, 'chunk #{position}', datetime('now'), datetime('now')) RETURNING id"
      )

    chunk_id
  end

  defp insert_embedding!(chunk_id, vector) do
    {:ok, _} =
      Ecto.Adapters.SQL.query(
        Repo,
        "INSERT INTO chunk_embeddings (chunk_id, embedding) VALUES (?1, ?2)",
        [chunk_id, Jason.encode!(vector)]
      )
  end

  defp query(sql) do
    case Ecto.Adapters.SQL.query(Repo, sql, []) do
      {:ok, %{num_rows: n, rows: rows}} -> {n, rows}
      {:error, error} -> {:error, error}
    end
  end
end
