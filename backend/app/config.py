from functools import lru_cache

from pydantic_settings import BaseSettings, SettingsConfigDict


class Settings(BaseSettings):
    """Runtime configuration loaded from environment variables or .env."""

    supabase_url: str
    supabase_service_role_key: str
    gemini_api_key: str
    gemini_triage_model: str = "gemini-3.5-flash-lite"
    gemini_analysis_model: str = "gemini-3.5-flash-lite"
    gemini_synthesis_model: str | None = "gemini-3.1-pro-preview"
    gemini_frontier_model: str | None = None
    gemini_synthesis_thinking_level: str = "xhigh"
    gemini_embedding_model: str = "gemini-embedding-001"
    embedding_dimensions: int = 768
    openalex_api_key: str | None = None
    openalex_email: str | None = None
    semantic_scholar_api_key: str | None = None
    unpaywall_email: str | None = None
    backend_api_secret: str | None = None
    bibsam_enabled: bool = False
    bibsam_proxy_url: str | None = None
    elsevier_api_key: str | None = None
    elsevier_inst_token: str | None = None
    wiley_tdm_token: str | None = None
    springer_api_key: str | None = None
    daily_triage_limit_per_area: int = 25
    historical_triage_limit_per_area: int = 100
    lookback_days_default: int = 7

    model_config = SettingsConfigDict(env_file=".env", extra="ignore")


@lru_cache(maxsize=1)
def get_settings() -> Settings:
    """Return cached application settings instance."""
    return Settings()  # type: ignore[call-arg]
