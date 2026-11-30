class User < ApplicationRecord
  self.table_name = 'GDN_User'
  self.primary_key = :UserID

  has_many   :discussions, foreign_key: :InsertUserID
  has_many   :comments,    foreign_key: :InsertUserID
  has_many   :user_badges, foreign_key: :UserID
  has_many   :badges,      through: :user_badges
  has_many   :user_roles,  foreign_key: :UserID
  has_many   :roles,       through: :user_roles
  has_many   :user_meta,   class_name: 'UserMeta', foreign_key: :UserID

  scope :find_by_username, lambda { |name|
    where('UPPER(Name) like ?', "%#{name.upcase}%").
    where('Name != ?', '[Deleted User]').
    order('Name asc')
  }
  scope :active,           -> { where('deleted != 1') }
  scope :profile_metadata, -> { includes(:roles, :user_meta, user_badges: [:badge], discussions: [:category, :creator, :last_user, :comments], comments: [:creator, discussion: [:category]]) }
  scope :with_discussions, -> { includes(discussions: [:category, :creator, :last_user, :comments]) }
  scope :with_comments,    -> { includes(comments: [:creator, discussion: [:category]]) }

  alias_attribute :name,            :Name
  alias_attribute :photo,           :Photo
  alias_attribute :email,           :Email
  alias_attribute :about,           :About
  alias_attribute :created,         :DateInserted
  alias_attribute :visit_count,     :CountVisits
  alias_attribute :last_active,     :DateLastActive
  alias_attribute :points,          :Points
  alias_attribute :show_email,      :ShowEmail
  alias_attribute :raw_attributes,  :Attributes
  alias_attribute :raw_preferences, :Preferences
  alias_attribute :deleted,         :Deleted

  def photo_url(size = 'small')
    Rails.cache.fetch("user_#{id}_photo_#{size}", expires_in: CACHE_TIME, race_condition_ttl: CACHE_TTL) do
      # avatars uploaded to vanilla will be stored in GDN_User.photo as,
      #   'userpics/F2IH2KPW2RWL/GBH6RG50OK5K.png'
      # but this will expand to several files, like:
      #   userpics/F2IH2KPW2RWL/nGBH6RG50OK5K.png PNG 40x40 40x40+0+0 8-bit sRGB 4240B 0.000u 0:00.001
      #   userpics/F2IH2KPW2RWL/pGBH6RG50OK5K.png PNG 250x250 250x250+0+0 8-bit sRGB 116627B 0.000u 0:00.000
      # sometimes these are directly under userpics/, sometimes there is an
      # intermediary directory
      # if 'size' requested is 'small' (the default), prepend 'n' to the image
      # filename, otherwise prepent 'p'
      if (photo =~ /\Auserpics\//)
        prefix = (size == 'small') ? 'n' : 'p'
        photo.gsub(/\/(\w+\.[A-Za-z]{3,4})\z/, "/#{prefix}"+'\1')

      # if the photo is to an external URL, it will work or it won't
      elsif (photo =~ /\Ahttps?:\/\//)
        photo

      # if there is no photo, or if the photo is something unexpected
      # (not in userpics/ and not an external URL), try gravatar, falling back to
      # a DiceBear Bottts avatar using the email hash as a seed
      else
        email_hash = Digest::MD5.hexdigest(email.downcase)
        dicebear_fallback = ERB::Util.url_encode("https://api.dicebear.com/8.x/bottts/png/seed=#{email_hash}")
        gravatar_size = (size == 'small') ? '40' : '200'
        "https://gravatar.com/avatar/#{email_hash}?s=#{gravatar_size}&d=#{dicebear_fallback}"
      end
    end
  end

  def show_email?
    show_email == 1
  end

  def private?
    Rails.cache.fetch("user_#{id}_private", expires_in: CACHE_TIME, race_condition_ttl: CACHE_TTL) do
      attributes.is_a?(Hash) or return false
      attributes['Private'] == '1'
    end
  end

  def deleted?
    Rails.cache.fetch("user_#{id}_deleted", expires_in: CACHE_TIME, race_condition_ttl: CACHE_TTL) do
      deleted == 1
    end
  end

  def pronouns
    user_pronouns = user_meta.type('Profile.Pronouns').first
    user_pronouns ? user_pronouns.value : ''
  end

  def skills
    user_skills = user_meta.type('Profile.Skills').first
    user_skills ? user_skills.value : ''
  end

  # if this user's email was previously visible in the archive and they want it
  # hidden, hide it
  def hide_email!
    logger.info "Hiding user #{name}'s email..."
    unless show_email?
      logger.info "Email already hidden!"
      return
    end
    update_attribute(:ShowEmail, 0)
    clear_user_cache!
  end

  # will anonymize a user in the archive and optionally remove their content
  # obviously, if other users mention a deleted user by name or quote their
  # content in their own comments, that will remain.
  # see the Vanilla source code for more details on how vanilla handled
  # deleting users, which is what this is based on
  def anonymize!(remove_content: false)
    logger.info "Anonymyzing user #{name}#{remove_content ? ' and removing their content' : ''}..."

    auth_sql = User.sanitize_sql_array(["delete from GDN_UserAuthentication where UserID=?", id])
    logger.info "\t GDN_UserAuthentication: #{auth_sql}"
    User.connection.execute(auth_sql)

    role_sql = User.sanitize_sql_array(["delete from GDN_UserRole where UserID=?", id])
    logger.info "\t GDN_UserRole: #{role_sql}"
    User.connection.execute(role_sql)

    invite_sql = User.sanitize_sql_array(["delete from GDN_Invitation where InsertUserID=? or AcceptedUserID=?", id, id])
    logger.info "\t GDN_Invitation: #{invite_sql}"
    User.connection.execute(invite_sql)

    activity_sql = User.sanitize_sql_array(["delete from GDN_Activity where InsertUserID=?", id])
    logger.info "\t GDN_Activity: #{activity_sql}"
    User.connection.execute(activity_sql)

    log_sql = User.sanitize_sql_array(["delete from GDN_Log where RecordUserID=? and Operation='Pending'", id])
    logger.info "\t GDN_Log: #{log_sql}"
    User.connection.execute(log_sql)

    usercat_sql = User.sanitize_sql_array(["delete from GDN_UserCategory where UserID=?", id])
    logger.info "\t GDN_UserCategory: #{usercat_sql}"
    User.connection.execute(usercat_sql)

    badge_sql = User.sanitize_sql_array(["delete from GDN_BadgeAward where UserID=?", id])
    logger.info "\t GDN_BadgeAward: #{badge_sql}"
    User.connection.execute(badge_sql)

    points_sql = User.sanitize_sql_array(["delete from GDN_UserPoints where UserID=?", id])
    logger.info "\t GDN_UserPoints: #{points_sql}"
    User.connection.execute(points_sql)

    draft_sql = User.sanitize_sql_array(["delete from GDN_Draft where InsertUserID=?", id])
    logger.info "\t GDN_Draft: #{draft_sql}"
    User.connection.execute(draft_sql)

    user_pw         = SecureRandom.hex(16)
    user_email      = "user_#{id}@deleted.invalid"
    user_sql_common = "update GDN_User set
                         Name='[Deleted User]',
                         Photo='',
                         About='',
                         Title='',
                         Location='',
                         Password=:password,
                         HashMethod='Random',
                         About='',
                         Email=:email,
                         ShowEmail='0',
                         Gender='u',
                         CountVisits=0,
                         CountInvitations=0,
                         CountNotifications=0,
                         InviteUserID=null,
                         DiscoveryText='',
                         Preferences=null,
                         Permissions=null,
                         Attributes=null,
                         DateSetInvitations=null,
                         DateOfBirth=null,
                         DateFirstVisit=null,
                         DateLastActive=null,
                         DateUpdated=SYSDATE(),
                         InsertIPAddress=null,
                         LastIPAddress=null,
                         HourOffset='0',
                         Score=null,
                         Admin=0,
                         Points=0,
                         Deleted=1"

    if remove_content
      discussion1_sql = User.sanitize_sql_array(["delete from GDN_UserDiscussion where UserID=?", id])
      logger.info "\t GDN_UserDiscussion: #{discussion1_sql}"
      User.connection.execute(discussion1_sql)

      user_sql = User.sanitize_sql_array([
        "#{user_sql_common},
          CountDiscussions=0,
          CountUnreadDiscussions=0,
          CountComments=0,
          CountDrafts=0,
          CountBookmarks=0
        where UserID=:user_id", password: user_pw, email: user_email, user_id: id])
      logger.info "\t GDN_User: #{user_sql}"
      User.connection.execute(user_sql)

      discussion2_sql = User.sanitize_sql_array(["update GDN_Discussion set Body='The user and all related content has been deleted.', Format='Deleted' where InsertUserID=?", id])
      logger.info "\t GDN_UserDiscussion: #{discussion2_sql}"
      User.connection.execute(discussion2_sql)

      comment_sql = User.sanitize_sql_array(["update GDN_Comment set Body='The user and all related content has been deleted.', Format='Deleted' where InsertUserID=?", id])
      logger.info "\t GDN_Comment: #{comment_sql}"
      User.connection.execute(comment_sql)
    else
      user_sql = User.sanitize_sql_array([
        "#{user_sql_common}
        where UserID=:user_id", password: user_pw, email: user_email, user_id: id])
      logger.info "\t GDN_User: #{user_sql}"
      User.connection.execute(user_sql)
    end

    clear_user_cache!
  end

  private

  # after updating a user, the rails cache must be cleared - wipe it all as
  # opposed to hunting for just what we know has cached the user's info
  def clear_user_cache!
    logger.info "Clearing rails cache..."
    cleared = Rails.cache.clear
    logger.info "Cleared #{cleared ? cleared.size : 'no'} cached items!"
  end

  # vanilla stores random JSON data in a few text fields - parse them in case
  # something in there is needed
  # parse_json() is defined in ApplicationRecord
  def attributes
    parse_json(raw_attributes)
  end
  def preferences
    parse_json(raw_preferences)
  end

end
