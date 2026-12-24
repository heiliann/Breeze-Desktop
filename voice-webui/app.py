"""Breeze Console: local-only browser UI, MLX-Audio TTS proxy, and cloud LLM chat."""
from __future__ import annotations

import os
import re
from pathlib import Path

import httpx
import uvicorn
from dotenv import load_dotenv
from fastapi import FastAPI, HTTPException
from fastapi.responses import FileResponse, Response
from pydantic import BaseModel, Field

BASE_DIR = Path(__file__).resolve().parent
PROJECT_DIR = BASE_DIR.parent
load_dotenv(BASE_DIR / ".env")

MODEL_PATH = str((PROJECT_DIR / "models" / "Breeze-TTS-2-mlx-8bit").resolve())
TTS_URL = os.getenv("TTS_URL", "http://127.0.0.1:8000/v1/audio/speech")
TTS_MODEL = os.getenv("TTS_MODEL", MODEL_PATH)
LLM_API_KEY = os.getenv("LLM_API_KEY", "").strip()
LLM_BASE_URL = os.getenv("LLM_BASE_URL", "https://api.deepseek.com").rstrip("/")
LLM_MODEL = os.getenv("LLM_MODEL", "deepseek-flash")

VOICE_DEFAULT = (
    "日常聊天中的年轻女性，说话自然随意，音色柔和但不过分甜美。"
    "像和熟悉的朋友面对面交流，语气真实克制，不使用播音腔。"
)

SYSTEM_DEFAULT = (
    "你是一位自然、亲切的中文语音聊天助手。"
    "用日常口语回答，平时回复控制在约80字以内；"
    "除非用户明确要求，不用Markdown、表情符号、项目符号或舞台指令。"
    "复杂问题可以适当详细。"
)

app = FastAPI(title="Breeze Console (local only)", docs_url=None, redoc_url=None)


class SpeechIn(BaseModel):
    text: str = Field(min_length=1, max_length=1000)
    instruction: str = Field(default=VOICE_DEFAULT, max_length=600)


class HistoryMessage(BaseModel):
    role: str
    content: str = Field(min_length=1, max_length=3000)


class ChatIn(BaseModel):
    message: str = Field(min_length=1, max_length=3000)
    history: list[HistoryMessage] = Field(default_factory=list, max_length=14)
    system_prompt: str = Field(default=SYSTEM_DEFAULT, max_length=2000)


def simplify_error(response: httpx.Response, prefix: str) -> HTTPException:
    try:
        payload = response.json()
        raw = payload.get("error", payload.get("detail", payload)) if isinstance(payload, dict) else payload
        if isinstance(raw, dict):
            raw = raw.get("message", raw.get("detail", str(raw)))
        desc = str(raw)[:500]
    except Exception:
        desc = response.text[:500]
    return HTTPException(status_code=502, detail=f"{prefix}（HTTP {response.status_code}）：{desc}")


@app.get("/")
async def home():
    return FileResponse(BASE_DIR / "index.html")


@app.get("/style.css")
async def stylesheet():
    return FileResponse(BASE_DIR / "style.css", media_type="text/css")


@app.get("/app.js")
async def javascript():
    return FileResponse(BASE_DIR / "app.js", media_type="application/javascript")


@app.get("/api/status")
async def status():
    base = TTS_URL.split("/v1/audio/speech")[0]
    try:
        async with httpx.AsyncClient(timeout=3) as client:
            result = await client.get(base + "/v1/models")
        tts_running = result.status_code == 200
    except httpx.RequestError:
        tts_running = False
    return {
        "tts_running": tts_running,
        "model_on_disk": Path(TTS_MODEL).is_dir() if TTS_MODEL.startswith("/") else None,
        "llm_configured": bool(LLM_API_KEY and not LLM_API_KEY.startswith("在这里")),
        "llm_model": LLM_MODEL,
    }


@app.post("/api/speech")
async def speech(payload: SpeechIn):
    if TTS_MODEL.startswith("/") and not Path(TTS_MODEL).is_dir():
        raise HTTPException(status_code=400, detail=f"找不到本地模型目录：{TTS_MODEL}")
    text = payload.text.strip()
    if not text:
        raise HTTPException(status_code=400, detail="请输入需要合成的文字")
    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(600.0, connect=10.0)) as client:
            result = await client.post(TTS_URL, json={
                "model": TTS_MODEL,
                "input": text,
                "voice": "S0",
                "instruct": payload.instruction.strip() or VOICE_DEFAULT,
                "response_format": "wav",
                "stream": False,
            })
    except httpx.ConnectError:
        raise HTTPException(status_code=503, detail="无法连接 MLX-Audio。请确认另一个终端已启动 8000 端口的 TTS 服务")
    except httpx.TimeoutException:
        raise HTTPException(status_code=504, detail="TTS 推理超时，请检查 MLX-Audio 终端日志")
    except httpx.RequestError as exc:
        raise HTTPException(status_code=502, detail=f"TTS 请求失败：{type(exc).__name__}")
    if result.status_code != 200:
        raise simplify_error(result, "本地 TTS 出错")
    audio = result.content
    if len(audio) < 44 or audio[:4] != b"RIFF" or audio[8:12] != b"WAVE":
        raise HTTPException(status_code=502, detail="TTS 返回内容不是有效 WAV，请查看 MLX-Audio 日志")
    return Response(content=audio, media_type="audio/wav", headers={"Cache-Control": "no-store"})


@app.post("/api/chat")
async def chat(payload: ChatIn):
    if not LLM_API_KEY or LLM_API_KEY.startswith("在这里"):
        raise HTTPException(status_code=400, detail="还没有配置在线 LLM API Key，请先编辑 voice-webui/.env")

    history = [
        {"role": message.role, "content": message.content}
        for message in payload.history[-12:]
        if message.role in ("user", "assistant") and message.content.strip()
    ]
    messages = [
        {"role": "system", "content": payload.system_prompt or SYSTEM_DEFAULT},
        *history,
        {"role": "user", "content": payload.message.strip()},
    ]
    body = {"model": LLM_MODEL, "messages": messages, "max_tokens": 400, "stream": False}
    if re.search(r"(^|[./])deepseek\.com$", LLM_BASE_URL.split("://")[-1].split("/")[0]):
        body["thinking"] = {"type": "disabled"}

    try:
        async with httpx.AsyncClient(timeout=httpx.Timeout(120.0, connect=10.0)) as client:
            result = await client.post(
                f"{LLM_BASE_URL}/chat/completions",
                headers={"Authorization": f"Bearer {LLM_API_KEY}", "Content-Type": "application/json"},
                json=body,
            )
    except httpx.TimeoutException:
        raise HTTPException(status_code=504, detail="云端 LLM 响应超时，请重试")
    except httpx.RequestError as exc:
        raise HTTPException(status_code=502, detail=f"连接在线 LLM 失败：{type(exc).__name__}")
    if result.status_code != 200:
        raise simplify_error(result, "在线 LLM 出错")
    try:
        answer = result.json()["choices"][0]["message"]["content"]
        if not isinstance(answer, str) or not answer.strip():
            raise ValueError("empty response")
    except (KeyError, IndexError, TypeError, ValueError):
        raise HTTPException(status_code=502, detail="在线 LLM 没有返回有效文字内容")
    return {"answer": answer.strip(), "model": LLM_MODEL}


if __name__ == "__main__":
    print("Breeze Console: http://127.0.0.1:7861")
    uvicorn.run(app, host="127.0.0.1", port=7861, log_level="info")
