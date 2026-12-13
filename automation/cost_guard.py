"""Report remaining Free-plan credits and how long they last. Read-only.

On the Free plan the account closes when credits reach zero, so this exits 1
when credits fall below the reserve.
"""
import argparse
import sys
from datetime import datetime, timezone

import boto3


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hourly-rate", type=float, default=0.49, help="USD per hour while the platform is up")
    parser.add_argument("--reserve", type=float, default=20.0, help="USD to keep untouched")
    args = parser.parse_args()

    # The Free Tier API is only served from us-east-1.
    state = boto3.client("freetier", region_name="us-east-1").get_account_plan_state()
    credits = state.get("accountPlanRemainingCredits", {}).get("amount")
    expires = state.get("accountPlanExpirationDate")

    print(f"plan: {state.get('accountPlanType')} ({state.get('accountPlanStatus')})")
    if expires:
        days = (expires - datetime.now(timezone.utc)).days
        print(f"plan ends: {expires:%Y-%m-%d} ({days} days)")
    if credits is None:
        print("remaining credits: not reported for this account")
        return 0

    usable = max(credits - args.reserve, 0)
    hours = usable / args.hourly_rate
    print(f"remaining credits: ${credits:.2f}")
    print(f"usable above ${args.reserve:.0f} reserve: ${usable:.2f}")
    print(f"runway at ${args.hourly_rate}/h: {hours:.0f} hours, about {hours / 4:.0f} four-hour sessions")

    if usable <= 0:
        print("STOP: credits are at or below the reserve")
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
