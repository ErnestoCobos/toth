# Toth ML Server

Lightweight ML inference server for the Toth Trading Terminal.

## Quick Start

```bash
cd toth-ml
pip install -r requirements.txt

# Train initial model (synthetic data)
python train.py

# Start server
uvicorn server:app --host 127.0.0.1 --port 8000
```

## API

### POST /predict
```json
{"features": [0.01, 0.03, 45.0, 0.002, 0.5, 0.3]}
```
Response:
```json
{"signal": "buy", "confidence": 0.72, "probabilities": {"sell": 0.1, "hold": 0.18, "buy": 0.72}}
```

### GET /health
Returns server status and model info.

## Feature Vector (order matters!)

| Index | Feature | Description |
|-------|---------|-------------|
| 0 | return | Period-over-period return |
| 1 | volatility | (High-Low)/Close |
| 2 | rsi | RSI-14 |
| 3 | macd | EMA(12) - EMA(26) |
| 4 | social_lag1 | Social composite score @ -1hr |
| 5 | social_lag3 | Social composite avg @ -3hrs |
