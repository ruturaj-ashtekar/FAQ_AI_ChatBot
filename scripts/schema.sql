-- FAQ AI Chatbot: MySQL 8.x schema
-- Run with:  mysql -u root -p < schema.sql

CREATE DATABASE IF NOT EXISTS faq_bot
  CHARACTER SET utf8mb4
  COLLATE utf8mb4_unicode_ci;
USE faq_bot;

-- ---------------------------------------------------------------
-- 1. Departments
-- ---------------------------------------------------------------
CREATE TABLE departments (
  id          INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  name        VARCHAR(150) NOT NULL UNIQUE,
  created_at  TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 2. Users (created on first OAuth 2.0 login)
--    No passwords stored: authentication is done by the OAuth provider.
-- ---------------------------------------------------------------
CREATE TABLE users (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  oauth_provider  VARCHAR(50)  NOT NULL,            -- e.g. 'google', 'microsoft'
  oauth_subject   VARCHAR(255) NOT NULL,            -- provider's unique user id ('sub')
  email           VARCHAR(255) NOT NULL,
  full_name       VARCHAR(150) NOT NULL,
  department_id   INT UNSIGNED NULL,
  role            ENUM('user','staff','admin') NOT NULL DEFAULT 'user',
  is_active       BOOLEAN NOT NULL DEFAULT TRUE,
  created_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  last_login_at   TIMESTAMP NULL,
  UNIQUE KEY uq_provider_subject (oauth_provider, oauth_subject),
  UNIQUE KEY uq_email (email),
  CONSTRAINT fk_users_department
    FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE SET NULL
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 3. Login sessions / refresh tokens
--    Store only a HASH of the token, never the token itself.
-- ---------------------------------------------------------------
CREATE TABLE sessions (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  user_id      BIGINT UNSIGNED NOT NULL,
  token_hash   CHAR(64) NOT NULL UNIQUE,            -- SHA-256 hex
  ip_address   VARCHAR(45) NULL,
  user_agent   VARCHAR(255) NULL,
  created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  expires_at   TIMESTAMP NOT NULL,
  revoked_at   TIMESTAMP NULL,
  KEY idx_sessions_user (user_id),
  KEY idx_sessions_expiry (expires_at),
  CONSTRAINT fk_sessions_user
    FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 4. FAQ categories and the FAQ knowledge base
-- ---------------------------------------------------------------
CREATE TABLE faq_categories (
  id          INT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  name        VARCHAR(100) NOT NULL UNIQUE
) ENGINE=InnoDB;

CREATE TABLE faqs (
  id             BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  category_id    INT UNSIGNED NULL,
  department_id  INT UNSIGNED NULL,                 -- owner dept, NULL = general
  question       TEXT NOT NULL,
  answer         TEXT NOT NULL,
  language       CHAR(2) NOT NULL DEFAULT 'en',
  status         ENUM('draft','active','archived') NOT NULL DEFAULT 'draft',
  created_by     BIGINT UNSIGNED NULL,
  updated_by     BIGINT UNSIGNED NULL,
  created_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  updated_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  KEY idx_faqs_status (status),
  FULLTEXT KEY ft_faqs_text (question, answer),     -- simple keyword search
  CONSTRAINT fk_faqs_category   FOREIGN KEY (category_id)   REFERENCES faq_categories(id) ON DELETE SET NULL,
  CONSTRAINT fk_faqs_department FOREIGN KEY (department_id) REFERENCES departments(id)    ON DELETE SET NULL,
  CONSTRAINT fk_faqs_created_by FOREIGN KEY (created_by)    REFERENCES users(id)          ON DELETE SET NULL,
  CONSTRAINT fk_faqs_updated_by FOREIGN KEY (updated_by)    REFERENCES users(id)          ON DELETE SET NULL
) ENGINE=InnoDB;

-- Optional: alternative phrasings of the same FAQ (improves matching)
CREATE TABLE faq_variants (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  faq_id      BIGINT UNSIGNED NOT NULL,
  phrasing    TEXT NOT NULL,
  CONSTRAINT fk_variants_faq FOREIGN KEY (faq_id) REFERENCES faqs(id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- Optional: embeddings for semantic search (store the vector as JSON or BLOB)
CREATE TABLE faq_embeddings (
  faq_id      BIGINT UNSIGNED PRIMARY KEY,
  model_name  VARCHAR(100) NOT NULL,
  embedding   JSON NOT NULL,
  updated_at  TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP,
  CONSTRAINT fk_embeddings_faq FOREIGN KEY (faq_id) REFERENCES faqs(id) ON DELETE CASCADE
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 5. Conversations and messages (chat history)
--    department_id is copied at chat time so reports stay correct
--    even if the user later changes department.
-- ---------------------------------------------------------------
CREATE TABLE conversations (
  id             BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  user_id        BIGINT UNSIGNED NOT NULL,
  department_id  INT UNSIGNED NULL,
  started_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  ended_at       TIMESTAMP NULL,
  KEY idx_conv_user (user_id),
  KEY idx_conv_started (started_at),
  CONSTRAINT fk_conv_user       FOREIGN KEY (user_id)       REFERENCES users(id)       ON DELETE CASCADE,
  CONSTRAINT fk_conv_department FOREIGN KEY (department_id) REFERENCES departments(id) ON DELETE SET NULL
) ENGINE=InnoDB;

CREATE TABLE messages (
  id                BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  conversation_id   BIGINT UNSIGNED NOT NULL,
  question          TEXT NOT NULL,
  answer            TEXT NULL,
  matched_faq_id    BIGINT UNSIGNED NULL,           -- FAQ used to answer, if any
  confidence        DECIMAL(4,3) NULL,              -- 0.000 to 1.000
  answer_source     ENUM('faq','model','cache','fallback') NOT NULL DEFAULT 'model',
  is_answered       BOOLEAN NOT NULL DEFAULT TRUE,  -- FALSE = bot said "I don't know"
  response_ms       INT UNSIGNED NULL,              -- time taken to reply
  created_at        TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_msg_conv (conversation_id),
  KEY idx_msg_created (created_at),
  KEY idx_msg_unanswered (is_answered, created_at),
  FULLTEXT KEY ft_msg_question (question),
  CONSTRAINT fk_msg_conv FOREIGN KEY (conversation_id) REFERENCES conversations(id) ON DELETE CASCADE,
  CONSTRAINT fk_msg_faq  FOREIGN KEY (matched_faq_id)  REFERENCES faqs(id)          ON DELETE SET NULL
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 6. Feedback on answers
-- ---------------------------------------------------------------
CREATE TABLE feedback (
  id          BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  message_id  BIGINT UNSIGNED NOT NULL,
  user_id     BIGINT UNSIGNED NOT NULL,
  rating      TINYINT NOT NULL,                     -- 1 = helpful, -1 = not helpful
  comment     VARCHAR(500) NULL,
  created_at  TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  UNIQUE KEY uq_feedback_once (message_id, user_id),
  CONSTRAINT fk_fb_message FOREIGN KEY (message_id) REFERENCES messages(id) ON DELETE CASCADE,
  CONSTRAINT fk_fb_user    FOREIGN KEY (user_id)    REFERENCES users(id)    ON DELETE CASCADE
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 7. Review queue: unanswered questions an admin turns into new FAQs
-- ---------------------------------------------------------------
CREATE TABLE review_queue (
  id              BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  message_id      BIGINT UNSIGNED NOT NULL UNIQUE,
  status          ENUM('pending','converted','dismissed') NOT NULL DEFAULT 'pending',
  resulting_faq_id BIGINT UNSIGNED NULL,
  reviewed_by     BIGINT UNSIGNED NULL,
  reviewed_at     TIMESTAMP NULL,
  created_at      TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  CONSTRAINT fk_rq_message  FOREIGN KEY (message_id)       REFERENCES messages(id) ON DELETE CASCADE,
  CONSTRAINT fk_rq_faq      FOREIGN KEY (resulting_faq_id) REFERENCES faqs(id)     ON DELETE SET NULL,
  CONSTRAINT fk_rq_reviewer FOREIGN KEY (reviewed_by)      REFERENCES users(id)    ON DELETE SET NULL
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 8. Audit log (security and admin actions)
-- ---------------------------------------------------------------
CREATE TABLE audit_logs (
  id           BIGINT UNSIGNED AUTO_INCREMENT PRIMARY KEY,
  user_id      BIGINT UNSIGNED NULL,
  action       VARCHAR(100) NOT NULL,               -- 'login', 'login_failed', 'faq_edit', 'export' ...
  target_type  VARCHAR(50) NULL,
  target_id    BIGINT UNSIGNED NULL,
  details      JSON NULL,
  ip_address   VARCHAR(45) NULL,
  created_at   TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP,
  KEY idx_audit_user (user_id),
  KEY idx_audit_action (action, created_at),
  CONSTRAINT fk_audit_user FOREIGN KEY (user_id) REFERENCES users(id) ON DELETE SET NULL
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 9. Daily analytics summary (filled by a scheduled job for fast dashboards)
-- ---------------------------------------------------------------
CREATE TABLE analytics_daily (
  report_date       DATE NOT NULL,
  department_id     INT UNSIGNED NOT NULL DEFAULT 0, -- 0 = all departments
  total_questions   INT UNSIGNED NOT NULL DEFAULT 0,
  answered          INT UNSIGNED NOT NULL DEFAULT 0,
  unanswered        INT UNSIGNED NOT NULL DEFAULT 0,
  avg_response_ms   INT UNSIGNED NULL,
  helpful_count     INT UNSIGNED NOT NULL DEFAULT 0,
  not_helpful_count INT UNSIGNED NOT NULL DEFAULT 0,
  PRIMARY KEY (report_date, department_id)
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- 10. App settings (editable by admins without redeploying)
-- ---------------------------------------------------------------
CREATE TABLE settings (
  setting_key    VARCHAR(100) PRIMARY KEY,
  setting_value  TEXT NOT NULL,
  updated_at     TIMESTAMP NOT NULL DEFAULT CURRENT_TIMESTAMP ON UPDATE CURRENT_TIMESTAMP
) ENGINE=InnoDB;

-- ---------------------------------------------------------------
-- Starter data
-- ---------------------------------------------------------------
INSERT INTO departments (name) VALUES ('General'), ('Finance'), ('Health'), ('Education');

INSERT INTO faq_categories (name) VALUES ('Account'), ('Services'), ('Payments'), ('Other');

INSERT INTO settings (setting_key, setting_value) VALUES
  ('bot_name', 'FAQ Assistant'),
  ('greeting', 'Hello! Ask me a question.'),
  ('fallback_reply', 'Sorry, I don''t know that one. Your question has been sent for review.'),
  ('min_confidence', '0.600');

-- ---------------------------------------------------------------
-- Example reports
-- ---------------------------------------------------------------
-- Top 10 most asked questions this month:
--   SELECT question, COUNT(*) AS times_asked
--   FROM messages
--   WHERE created_at >= DATE_FORMAT(NOW(), '%Y-%m-01')
--   GROUP BY question ORDER BY times_asked DESC LIMIT 10;
--
-- Questions per department:
--   SELECT d.name, COUNT(*) AS total
--   FROM messages m
--   JOIN conversations c ON c.id = m.conversation_id
--   JOIN departments d   ON d.id = c.department_id
--   GROUP BY d.name ORDER BY total DESC;
--
-- Unanswered questions to review:
--   SELECT id, question, created_at FROM messages
--   WHERE is_answered = FALSE ORDER BY created_at DESC;
