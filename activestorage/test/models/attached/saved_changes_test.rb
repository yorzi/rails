# frozen_string_literal: true

require "test_helper"
require "database/setup"

class ActiveStorage::SavedAttachmentChangesTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  self.use_transactional_tests = false

  setup do
    @user = User.create!(name: "Josh")
  end

  teardown do
    @user.destroy!
    ActiveStorage::Blob.all.each(&:purge)
  end

  test "a pending replacement leaves the saved file available until the next save" do
    first = upload("first")
    User.transaction do
      @user.avatar.attach(first)
      @user.avatar = upload("second")
    end

    first[:io].close
    assert_equal "first", User.find(@user.id).avatar.download
    assert_equal "second.txt", @user.avatar.filename.to_s
    assert_not ActiveStorage::Blob.service.exist?(@user.avatar.key)

    @user.save!
    assert_equal "second", @user.reload.avatar.download
  end

  test "a pending clear leaves all the saved files available until the next save" do
    User.transaction do
      @user.highlights.attach(upload("first"))
      @user.highlights.attach(upload("second"))
      @user.highlights = []
    end

    assert_equal %w[ first second ], User.find(@user.id).highlights.map(&:download)
    @user.save!
    assert_not @user.reload.highlights.attached?
  end

  test "a later save uploads only the remaining files" do
    first = upload("first")
    User.transaction do
      @user.highlights.attach(first)
      @user.name = "Tina"
      @user.highlights.attach(upload("second"))
    end

    first[:io].close
    assert_equal [ "first" ], User.find(@user.id).highlights.map(&:download)
    @user.save!
    assert_equal %w[ first second ], @user.reload.highlights.map(&:download)
  end

  test "a saved replacement supersedes the previous upload" do
    User.transaction do
      @user.avatar.attach(upload("first"))
      @user.avatar.attach(upload("second"))
    end

    assert_equal "second", @user.reload.avatar.download
  end

  test "rolling back a savepoint keeps the outer upload and the pending removal" do
    User.transaction do
      @user.avatar.attach(upload("first"))
      @user.avatar = nil
      User.transaction(requires_new: true) do
        @user.save!
        raise ActiveRecord::Rollback
      end
      @user.reload_avatar_attachment
    end

    assert_equal "first", User.find(@user.id).avatar.download
    @user.save!
    assert_not @user.reload.avatar.attached?
  end

  test "a touch after rollback keeps pending removals for the next save" do
    @user.avatar.attach(upload("avatar"))
    @user.highlights.attach(upload("first"), upload("second"))
    @user.avatar = nil
    @user.highlights = []

    User.transaction do
      @user.save!
      raise ActiveRecord::Rollback
    end

    @user.reload_avatar_attachment
    @user.highlights_attachments.reload
    2.times { @user.touch }
    @user.save!

    assert_empty @user.attachment_changes
    @user.save!
    assert_not @user.reload.avatar.attached?
    assert_not @user.highlights.attached?
  end

  test "a touch after rollback keeps a partial removal with no new blobs" do
    @user.highlights.attach(upload("first"), upload("second"))
    @user.highlights = [ @user.highlights.first.blob ]

    User.transaction do
      @user.save!
      raise ActiveRecord::Rollback
    end

    @user.highlights_attachments.reload
    @user.touch
    @user.save!

    assert_equal [ "first" ], @user.reload.highlights.map(&:download)
  end

  test "replacing a collection before its first save does not upload the discarded file" do
    @user.highlights = [ upload("first") ]
    discarded_key = @user.highlights.first.key
    @user.highlights = [ upload("second") ]
    @user.save!

    assert_equal [ "second" ], @user.reload.highlights.map(&:download)
    assert_not ActiveStorage::Blob.service.exist?(discarded_key)
  end

  test "a file removed from a collection can still be used by another attachment" do
    User.transaction do
      @user.highlights.attach(upload("first"), upload("second"))
      @user.avatar = @user.highlights.last.blob
      @user.highlights = [ @user.highlights.first.blob ]
      @user.save!
    end

    assert_equal [ "first" ], @user.reload.highlights.map(&:download)
    assert_equal "second", @user.avatar.download
  end

  test "saving the same blob by signed id preserves its original upload" do
    User.transaction do
      @user.avatar.attach(upload("first"))
      @user.avatar = @user.avatar.blob.signed_id
      @user.save!
    end

    assert_equal "first", @user.reload.avatar.download
  end

  test "a pending signed blob does not displace a saved upload" do
    blob = create_blob(data: "second")
    User.transaction do
      @user.avatar.attach(upload("first"))
      @user.avatar = blob.signed_id
    end

    assert_equal "first", User.find(@user.id).avatar.download
    @user.save!
    assert_equal blob, @user.reload.avatar.blob
  end

  test "detaching before commit cancels the upload" do
    key = nil
    User.transaction do
      @user.avatar.attach(upload("first"))
      key = @user.avatar.key
      @user.avatar.detach
    end

    assert_not @user.reload.avatar.attached?
    assert_not ActiveStorage::Blob.service.exist?(key)
  end

  test "saving a duplicate does not consume the original record's upload" do
    copy = User.transaction do
      @user.avatar.attach(upload("first"))
      @user.dup.tap { |user| user.update!(avatar: upload("second")) }
    end

    assert_equal "first", @user.reload.avatar.download
    assert_equal "second", copy.reload.avatar.download
  ensure
    copy&.destroy!
  end

  private
    def upload(data)
      { io: StringIO.new(data), filename: "#{data}.txt", content_type: "text/plain" }
    end
end
