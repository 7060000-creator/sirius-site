-- PostgreSQL DDL для платформы формализованных диспутов с ИИ судьёй
-- Схема отражает требования строгой очередности, бремени доказывания,
-- публикации итогов и права на переоткрытие (концепция «РосДиспут»).

-- === ENUMS ===============================================================
CREATE TYPE case_visibility AS ENUM ('public','private');
CREATE TYPE case_status AS ENUM (
  'DRAFT','INTAKE','VERIFICATION','EVIDENCE','DEBATE_RUNNING',
  'JUDGE_REVIEW','DECIDED','UNDERDETERMINED',
  'KB_PUBLISHED','REOPEN_REQUESTED','REOPENED'
);
CREATE TYPE role_in_case AS ENUM ('claimant','respondent','third_party','expert','observer');
CREATE TYPE standard_of_proof AS ENUM (
  'default','preponderance','clear_convincing','beyond_reasonable_doubt',
  'science','it_engineering'
);
CREATE TYPE evidence_type AS ENUM ('document','data','media','code','signature','other');
CREATE TYPE quality_class AS ENUM ('A','B','C','D','E');
CREATE TYPE arg_edge_type AS ENUM ('support','attack','undercut','rebuttal');
CREATE TYPE round_state AS ENUM ('PLANNED','ACTIVE','CLOSED');

-- === CORE ENTITIES =======================================================
CREATE TABLE users (
  id              UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  email           CITEXT UNIQUE NOT NULL,
  display_name    TEXT NOT NULL,
  locale          TEXT DEFAULT 'ru',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE cases (
  id                UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  title             TEXT NOT NULL,
  category          TEXT[] NOT NULL,
  visibility        case_visibility NOT NULL DEFAULT 'public',
  status            case_status NOT NULL DEFAULT 'DRAFT',
  standard          standard_of_proof NOT NULL DEFAULT 'default',
  jurisdiction      TEXT,
  rounds_cfg        JSONB NOT NULL,
  language_primary  TEXT NOT NULL,
  languages_additional TEXT[] NOT NULL DEFAULT '{}',
  consents          JSONB NOT NULL,
  created_by        UUID NOT NULL REFERENCES users(id),
  created_at        TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX cases_category_gin ON cases USING GIN (category);
CREATE INDEX cases_status_idx ON cases(status);

CREATE TABLE parties (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  user_id     UUID REFERENCES users(id),
  label       TEXT,
  role        role_in_case NOT NULL,
  UNIQUE (case_id, role, user_id)
);

CREATE TABLE key_issues (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  ordinal     INT NOT NULL CHECK (ordinal BETWEEN 1 AND 3),
  question    TEXT NOT NULL
);

CREATE TABLE claims (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  key_issue_id UUID REFERENCES key_issues(id) ON DELETE SET NULL,
  side        role_in_case NOT NULL CHECK (side IN ('claimant','respondent')),
  text        TEXT NOT NULL,
  created_by  UUID NOT NULL REFERENCES users(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX claims_case_idx ON claims(case_id);

CREATE TABLE evidence (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id       UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  claim_id      UUID REFERENCES claims(id) ON DELETE SET NULL,
  type          evidence_type NOT NULL,
  source        TEXT,
  file_ref      TEXT,
  file_hash     TEXT NOT NULL,
  signature_ref TEXT,
  labels_json   JSONB NOT NULL DEFAULT '{}'::jsonb,
  q_score       NUMERIC(4,3) CHECK (q_score BETWEEN 0 AND 1),
  quality       quality_class,
  uploaded_by   UUID NOT NULL REFERENCES users(id),
  created_at    TIMESTAMPTZ NOT NULL DEFAULT now()
);
CREATE INDEX evidence_case_claim_idx ON evidence(case_id, claim_id);
CREATE INDEX evidence_quality_idx ON evidence(quality);

CREATE TABLE argument_edges (
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  from_claim  UUID NOT NULL REFERENCES claims(id) ON DELETE CASCADE,
  to_claim    UUID NOT NULL REFERENCES claims(id) ON DELETE CASCADE,
  edge_type   arg_edge_type NOT NULL,
  PRIMARY KEY (case_id, from_claim, to_claim, edge_type)
);

CREATE TABLE rounds (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  ordinal     INT NOT NULL,
  state       round_state NOT NULL DEFAULT 'PLANNED',
  started_at  TIMESTAMPTZ,
  closed_at   TIMESTAMPTZ,
  UNIQUE (case_id, ordinal)
);

CREATE TABLE statements (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  round_id    UUID NOT NULL REFERENCES rounds(id) ON DELETE CASCADE,
  side        role_in_case NOT NULL CHECK (side IN ('claimant','respondent')),
  claim_id    UUID REFERENCES claims(id) ON DELETE SET NULL,
  text        TEXT NOT NULL,
  tokens_used INT NOT NULL DEFAULT 0,
  created_by  UUID NOT NULL REFERENCES users(id),
  created_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE decisions (
  case_id         UUID PRIMARY KEY REFERENCES cases(id) ON DELETE CASCADE,
  outcome         TEXT NOT NULL CHECK (outcome IN ('favor_A','favor_B','partial','undetermined')),
  confidence      NUMERIC(4,3) CHECK (confidence BETWEEN 0 AND 1),
  standard_applied standard_of_proof NOT NULL,
  rationale_ref   TEXT NOT NULL,
  argument_map_ref TEXT NOT NULL,
  counterfactuals JSONB NOT NULL DEFAULT '[]',
  created_at      TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE kb_articles (
  id            UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id       UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  slug          TEXT UNIQUE NOT NULL,
  visibility    case_visibility NOT NULL,
  content_ref   TEXT NOT NULL,
  version       INT NOT NULL DEFAULT 1,
  published_at  TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- === KYC/KYE ==============================================================
CREATE TABLE kye_artifacts (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  user_id      UUID NOT NULL REFERENCES users(id) ON DELETE CASCADE,
  provider     TEXT NOT NULL,
  kind         TEXT NOT NULL,
  payload      JSONB NOT NULL,
  verified     BOOLEAN NOT NULL DEFAULT false,
  score_delta  INT NOT NULL DEFAULT 0,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE kye_profiles (
  user_id      UUID PRIMARY KEY REFERENCES users(id) ON DELETE CASCADE,
  score        INT NOT NULL CHECK (score BETWEEN 0 AND 100),
  grade        TEXT NOT NULL CHECK (grade IN ('A','B','C','D','E')),
  updated_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

-- === TRANSLATIONS & GLOSSARY ==============================================
CREATE TABLE translations (
  id           UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id      UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  object_kind  TEXT NOT NULL,
  object_id    UUID NOT NULL,
  lang_from    TEXT NOT NULL,
  lang_to      TEXT NOT NULL,
  original_ref TEXT NOT NULL,
  translated_ref TEXT NOT NULL,
  quality_note TEXT,
  created_at   TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE TABLE glossary_terms (
  id          UUID PRIMARY KEY DEFAULT gen_random_uuid(),
  case_id     UUID NOT NULL REFERENCES cases(id) ON DELETE CASCADE,
  term_src    TEXT NOT NULL,
  term_dst    TEXT NOT NULL,
  context     TEXT
);

-- === AUDIT (WORM) ========================================================
CREATE TABLE audit_log (
  id         BIGSERIAL PRIMARY KEY,
  actor_id   UUID,
  action     TEXT NOT NULL,
  object     TEXT NOT NULL,
  object_id  UUID,
  ts         TIMESTAMPTZ NOT NULL DEFAULT now(),
  meta       JSONB NOT NULL DEFAULT '{}'
);

-- Рекомендация: включить RLS для таблиц cases, evidence, statements
-- и обеспечить неизменяемость audit_log средствами политики WORM.
