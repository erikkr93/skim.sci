from fastapi import FastAPI

app = FastAPI(title="skim.sci backend", version="0.1.0")


@app.get("/health")
async def health() -> dict[str, str]:
    return {"status": "ok", "service": "skim-sci-backend"}
