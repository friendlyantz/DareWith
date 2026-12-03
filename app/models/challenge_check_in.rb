# frozen_string_literal: true

class ChallengeCheckIn < ApplicationRecord
  DOUBT_WINDOW = 48.hours

  # Associations
  belongs_to :challenge_participant, counter_cache: true
  belongs_to :challenge_story, counter_cache: true
  has_one_attached :photo
  has_many :challenge_check_in_likes, dependent: :destroy
  has_many :liking_users, through: :challenge_check_in_likes, source: :user
  has_many :challenge_check_in_replies, -> { order(:created_at) }, dependent: :destroy
  has_many :challenge_check_in_doubts, -> { order(:created_at) }, dependent: :destroy

  # Enums
  # Disputed check-ins don't count toward streaks, the leaderboard or misses
  enum :status, %w[counted disputed].index_by(&:itself)

  # Validations
  validates :message, presence: true
  validates :amount, presence: true, numericality: {greater_than: 0, less_than: 100_000_000}, if: -> { challenge_story&.goal&.measured? }
  validate :whole_number_amount, if: -> { challenge_story&.goal&.whole_numbers? }
  validate :photo_size_validation

  # Scopes
  scope :today, -> { where(checked_in_on: Time.zone.today) }

  # Callbacks
  before_validation on: :create do
    self.checked_in_on ||= (created_at || Time.current).in_time_zone.to_date
  end

  before_validation do
    self.amount = nil unless challenge_story&.goal&.measured?
  end

  # Broadcasts must be after has_one_attached for Cloudinary compatibility)
  after_create_commit :broadcast_to_story_and_participant_feeds
  after_destroy_commit :remove_from_story_and_participant_feeds

  # Public methods
  def first_of_the_day?
    !ChallengeCheckIn.where(challenge_participant_id:, checked_in_on:).where.not(id:).exists?
  end

  # Mistakes are fixed by deleting and posting again, but only on the day, so settled results stay put
  def deletable_by?(user)
    challenge_participant.user_id == user&.id && checked_in_on == Time.zone.today
  end

  # Friends hear about your day once; later check-ins just show up in the feed
  def notify_other_participants
    return unless first_of_the_day?

    challenge_story.active_participants.where.not(id: challenge_participant_id).includes(:user).find_each do |participant|
      participant.user.notify(
        title: "#{challenge_participant.name} checked in",
        body: "#{challenge_story.title}: #{message.truncate(80)}",
        path: Rails.application.routes.url_helpers.challenge_story_path(challenge_story)
      )
    end
  end

  # Friends in the challenge, while doubts are open
  def doubtable_by?(user)
    user.present? && user.id != challenge_participant.user_id &&
      challenge_story.active_participants.exists?(user:) &&
      challenge_story.accepting_check_ins? && Time.current < doubts_close_at
  end

  # Whoever doubted it, until check-ins close. Taking a doubt back only helps the author
  def doubt_withdrawable_by?(user)
    user.present? && challenge_story.accepting_check_ins? && challenge_check_in_doubts.exists?(user:)
  end

  # 48 hours after posting, or when check-ins close, whichever is first
  def doubts_close_at
    [created_at + DOUBT_WINDOW, challenge_story.check_ins_close_at].min
  end

  def doubt!(user, note: nil)
    transaction do
      challenge_check_in_doubts.create!(user:, note:).tap { settle_dispute! }
    end
  end

  def withdraw_doubt!(user)
    transaction do
      challenge_check_in_doubts.find_by!(user:).destroy!
      # Never disputes it: one that closed as counted stays counted, even if friends left since
      settle_dispute! if disputed?
    end
  end

  # Disputed once more than half of the friends still in the challenge doubt it. With a single
  # friend a doubt only questions it, so in a pair one person can't wipe out the other's days.
  def settle_dispute!
    friends = challenge_story.active_participants.where.not(id: challenge_participant_id)
    doubts = challenge_check_in_doubts.where(user_id: friends.select(:user_id)).count
    update!(status: (friends.count >= 2 && doubts * 2 > friends.count) ? :disputed : :counted)
  end

  def liked_by?(user)
    return false unless user

    challenge_check_in_likes.exists?(user: user)
  end

  private

  def broadcast_to_story_and_participant_feeds
    broadcast_prepend_to challenge_story,
      target: "challenge_check_ins",
      partial: "challenge_check_ins/challenge_check_in",
      locals: {challenge_check_in: self, show_challenge: false}

    User.where(id: challenge_story.challenge_participants.select(:user_id)).find_each do |user|
      broadcast_prepend_to [user, "challenge_check_ins_feed"],
        target: "challenge_check_ins_feed",
        partial: "challenge_check_ins/challenge_check_in",
        locals: {challenge_check_in: self, show_challenge: true}
    end
  end

  def remove_from_story_and_participant_feeds
    broadcast_remove_to challenge_story

    User.where(id: challenge_story.challenge_participants.select(:user_id)).find_each do |user|
      broadcast_remove_to [user, "challenge_check_ins_feed"]
    end
  end

  # A saved 25 loads as BigDecimal("25"), which numericality's only_integer rejects
  def whole_number_amount
    return if amount.nil? || amount == amount.round

    errors.add(:amount, "must be a whole number")
  end

  def photo_size_validation
    return unless photo.present? && photo.blob.byte_size > 10.megabytes

    errors.add(:photo, "is too large (maximum 10MB)")
  end
end
