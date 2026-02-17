"""
Toth ML Model Training
Trains XGBoost classifier on historical feature data.
Usage:
    python train.py --data features.csv --output model/model.joblib
The features.csv should have columns:
    return, volatility, rsi, macd, social_lag1, social_lag3, label
Where label is: 0=sell, 1=hold, 2=buy
For initial testing, generates synthetic data if --data not provided.
"""
import argparse
import logging
from pathlib import Path

import numpy as np
import pandas as pd
import joblib
from sklearn.model_selection import TimeSeriesSplit
from sklearn.metrics import accuracy_score
from xgboost import XGBClassifier

logger = logging.getLogger("toth-train")

FEATURE_COLS = ["return", "volatility", "rsi", "macd", "social_lag1", "social_lag3"]


def generate_synthetic_data(n_samples: int = 5000, seed: int = 42) -> pd.DataFrame:
    """Generate synthetic feature data that mimics crypto market patterns."""
    rng = np.random.default_rng(seed)

    # Simulate returns with fat tails (Student-t)
    returns = rng.standard_t(df=5, size=n_samples) * 0.02
    volatility = np.abs(rng.normal(0.03, 0.015, n_samples))
    rsi = rng.uniform(10, 90, n_samples)
    macd = rng.normal(0, 0.005, n_samples)
    social_lag1 = rng.uniform(-1, 1, n_samples)
    social_lag3 = rng.uniform(-1, 1, n_samples)

    # Generate labels based on simple rules with noise
    labels = np.ones(n_samples, dtype=int)  # default: hold
    buy_mask = (returns > 0.005) & (rsi < 65) & (macd > 0)
    sell_mask = (returns < -0.005) & (rsi > 35) & (macd < 0)
    labels[buy_mask] = 2  # buy
    labels[sell_mask] = 0  # sell

    # Add noise: flip 15% of labels
    noise_idx = rng.choice(n_samples, size=int(0.15 * n_samples), replace=False)
    labels[noise_idx] = rng.integers(0, 3, size=len(noise_idx))

    return pd.DataFrame(
        {
            "return": returns,
            "volatility": volatility,
            "rsi": rsi,
            "macd": macd,
            "social_lag1": social_lag1,
            "social_lag3": social_lag3,
            "label": labels,
        }
    )


def train_model(df: pd.DataFrame, output_path: Path):
    X = df[FEATURE_COLS].values
    y = df["label"].values

    # Time-series cross-validation (no shuffling -- respects temporal order)
    tscv = TimeSeriesSplit(n_splits=5)

    model = XGBClassifier(
        n_estimators=200,
        max_depth=4,
        learning_rate=0.05,
        subsample=0.8,
        colsample_bytree=0.8,
        min_child_weight=5,
        objective="multi:softprob",
        num_class=3,
        eval_metric="mlogloss",
        use_label_encoder=False,
        random_state=42,
        n_jobs=-1,
    )

    # Evaluate with time-series CV
    cv_scores = []
    for fold, (train_idx, val_idx) in enumerate(tscv.split(X)):
        X_train, X_val = X[train_idx], X[val_idx]
        y_train, y_val = y[train_idx], y[val_idx]

        model.fit(X_train, y_train, eval_set=[(X_val, y_val)], verbose=False)

        val_pred = model.predict(X_val)
        acc = accuracy_score(y_val, val_pred)
        cv_scores.append(acc)
        print(f"  Fold {fold + 1}: accuracy = {acc:.4f}")

    print(f"\n  Mean CV Accuracy: {np.mean(cv_scores):.4f} +/- {np.std(cv_scores):.4f}")

    # Final training on all data
    model.fit(X, y, verbose=False)

    # Save model
    output_path.parent.mkdir(parents=True, exist_ok=True)
    joblib.dump(model, output_path)
    print(f"\n  Model saved to {output_path}")

    # Feature importance
    importance = dict(zip(FEATURE_COLS, model.feature_importances_))
    print("\n  Feature Importance:")
    for feat, imp in sorted(importance.items(), key=lambda x: -x[1]):
        print(f"    {feat}: {imp:.4f}")


def export_coreml(model, output_path: Path):
    """Export trained XGBoost model to CoreML format for on-device inference."""
    try:
        import coremltools as ct

        coreml_model = ct.converters.xgboost.convert(
            model,
            feature_names=FEATURE_COLS,
            class_labels=["sell", "hold", "buy"],
        )
        coreml_model.short_description = "Toth Trading Signal Model"
        coreml_model.author = "Toth ML Pipeline"
        coreml_path = output_path.with_suffix(".mlmodel")
        coreml_model.save(str(coreml_path))
        print(f"\n  CoreML model saved to {coreml_path}")
    except ImportError:
        print("\n  coremltools not installed. Install with: pip install coremltools")
    except Exception as e:
        print(f"\n  CoreML export failed: {e}")


def main():
    parser = argparse.ArgumentParser(description="Toth ML Model Training")
    parser.add_argument("--data", type=str, help="Path to features CSV")
    parser.add_argument("--output", type=str, default="model/model.joblib")
    parser.add_argument("--synthetic-samples", type=int, default=5000)
    args = parser.parse_args()

    if args.data:
        print(f"Loading data from {args.data}")
        df = pd.read_csv(args.data)
    else:
        print(
            f"Generating {args.synthetic_samples} synthetic samples for initial model..."
        )
        df = generate_synthetic_data(n_samples=args.synthetic_samples)

    print(f"\n  Dataset: {len(df)} samples")
    print(f"  Label distribution: {dict(df['label'].value_counts().sort_index())}")
    print(f"\nTraining XGBoost classifier...")

    train_model(df, Path(args.output))

    # Attempt CoreML export
    trained_model = joblib.load(Path(args.output))
    export_coreml(trained_model, Path(args.output))


if __name__ == "__main__":
    logging.basicConfig(level=logging.INFO)
    main()
