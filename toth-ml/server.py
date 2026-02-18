"""
Toth ML Inference Server
Accepts 6-feature vectors, returns buy/sell/hold signals.
Runs on http://127.0.0.1:8000 (matches AppConfig.pythonServiceURL)
Usage:
    cd toth-ml && pip install -r requirements.txt
    uvicorn server:app --host 127.0.0.1 --port 8000
"""
import logging
from pathlib import Path
from contextlib import asynccontextmanager

import numpy as np
from fastapi import FastAPI, HTTPException
from pydantic import BaseModel, field_validator
import joblib

logger = logging.getLogger("toth-ml")

# --- Models ---

class PredictRequest(BaseModel):
    features: list[float]

    @field_validator("features")
    @classmethod
    def validate_features(cls, v):
        if len(v) != 6:
            raise ValueError(f"Expected 6 features, got {len(v)}")
        if any(np.isnan(x) or np.isinf(x) for x in v):
            raise ValueError("Features must be finite numbers")
        return v


class PredictResponse(BaseModel):
    signal: str  # "buy" | "sell" | "hold"
    confidence: float  # 0-1
    probabilities: dict[str, float]  # per-class probabilities


class HealthResponse(BaseModel):
    status: str
    model_loaded: bool
    model_type: str | None
    feature_count: int


# --- App ---

MODEL_DIR = Path(__file__).parent / "model"
_model = None
_model_type = None


@asynccontextmanager
async def lifespan(app: FastAPI):
    global _model, _model_type
    model_path = MODEL_DIR / "model.joblib"
    if model_path.exists():
        _model = joblib.load(model_path)
        _model_type = type(_model).__name__
        logger.info(f"Loaded model: {_model_type} from {model_path}")
    else:
        logger.warning(
            f"No model found at {model_path}. Using threshold-based fallback."
        )
        _model = None
        _model_type = "fallback"
    yield


app = FastAPI(title="Toth ML Server", version="0.1.0", lifespan=lifespan)

SIGNAL_MAP = {0: "sell", 1: "hold", 2: "buy"}


@app.post("/predict", response_model=PredictResponse)
async def predict(req: PredictRequest):
    features = np.array(req.features).reshape(1, -1)
    if not np.isfinite(features).all():
        raise HTTPException(status_code=422, detail="Features must be finite numbers")

    if _model is not None:
        try:
            proba = _model.predict_proba(features)[0]  # [P(sell), P(hold), P(buy)]
            pred_idx = int(np.argmax(proba))
            signal = SIGNAL_MAP[pred_idx]
            confidence = float(proba[pred_idx])
            probabilities = {
                "sell": float(proba[0]),
                "hold": float(proba[1]),
                "buy": float(proba[2]),
            }
        except Exception as e:
            logger.error(f"Model inference failed: {e}")
            raise HTTPException(status_code=500, detail=str(e))
    else:
        # Fallback: momentum + RSI threshold-based signal
        # features = [return, volatility, rsi, macd, socialLag1, socialLag3]
        ret, vol, rsi, macd, social1, social3 = req.features

        score = (ret * 100) + (macd * 50) + ((social1 + social3) * 10) - (vol * 30)

        if rsi < 30 and score > 0:
            signal, confidence = "buy", min(0.7, 0.5 + abs(score) / 100)
        elif rsi > 70 and score < 0:
            signal, confidence = "sell", min(0.7, 0.5 + abs(score) / 100)
        else:
            signal, confidence = "hold", 0.6

        probabilities = {"sell": 0.0, "hold": 0.0, "buy": 0.0}
        probabilities[signal] = confidence
        remaining = 1.0 - confidence
        for k in probabilities:
            if k != signal:
                probabilities[k] = remaining / 2

    return PredictResponse(
        signal=signal, confidence=confidence, probabilities=probabilities
    )


@app.get("/health", response_model=HealthResponse)
async def health():
    return HealthResponse(
        status="ok",
        model_loaded=_model is not None,
        model_type=_model_type,
        feature_count=6,
    )
