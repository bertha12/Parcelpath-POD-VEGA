#!/usr/bin/env python3

# ==========================================================
# PARCELPATH-POD-VEGA
# APPLICATION SMOKE TEST
#
# Contributor: Kingsley Irechukwu
# Role: Monitoring and Automation Engineer
#
# Tests:
# 1. Homepage
# 2. API health
# 3. Distribution hubs
# 4. Price quotation
#
# Exit codes:
# 0 = All tests passed
# 1 = One or more tests failed
# ==========================================================

import argparse
import json
import os
import sys
from datetime import datetime
from urllib.request import urlopen
from urllib.parse import urlencode

# ----------------------------------------------------------
# CONFIGURATION
# ----------------------------------------------------------

TIMEOUT = 10

# ----------------------------------------------------------
# HTTP REQUEST FUNCTION
# ----------------------------------------------------------

def fetch(base_url, endpoint):
    url = base_url.rstrip("/") + endpoint

    with urlopen(url, timeout=TIMEOUT) as response:
        if response.status != 200:
            raise ValueError(f"HTTP {response.status}")

        return response.read()


# ----------------------------------------------------------
# JSON REQUEST FUNCTION
# ----------------------------------------------------------

def fetch_json(base_url, endpoint):
    response = fetch(base_url, endpoint)
    return json.loads(response)


# ----------------------------------------------------------
# TEST 1: HOMEPAGE
# ----------------------------------------------------------

def test_homepage(base_url):
    response = fetch(base_url, "/")
    content = response.decode("utf-8").lower()

    if "<html" not in content:
        raise ValueError("Homepage did not return HTML")

    return "Homepage returned HTTP 200 and HTML"


# ----------------------------------------------------------
# TEST 2: API HEALTH
# ----------------------------------------------------------

def test_health(base_url):
    data = fetch_json(base_url, "/api/health")

    if data.get("status") != "ok":
        raise ValueError("Application is unhealthy")

    if data.get("database") != "ok":
        raise ValueError("Database is unhealthy")

    return "Application and database are healthy"


# ----------------------------------------------------------
# TEST 3: DISTRIBUTION HUBS
# ----------------------------------------------------------

def test_hubs(base_url):
    data = fetch_json(base_url, "/api/hubs")
    hubs = data.get("hubs", [])

    if not isinstance(hubs, list):
        raise ValueError("Invalid hubs response")

    if len(hubs) != 5:
        raise ValueError(
            f"Expected 5 hubs, received {len(hubs)}"
        )

    return "All 5 distribution hubs returned"


# ----------------------------------------------------------
# TEST 4: PRICE QUOTATION
# ----------------------------------------------------------

def test_quote(base_url):
    parameters = urlencode({
        "from": "CHI",
        "to": "ATL",
        "weightKg": 2.5,
        "service": "express"
    })

    endpoint = "/api/quote?" + parameters
    data = fetch_json(base_url, endpoint)

    quote = data.get("quote", {})
    price = quote.get("priceCents")
    eta = quote.get("etaDays")

    if type(price) is not int or price <= 0:
        raise ValueError("Invalid quotation price")

    if type(eta) is not int or eta <= 0:
        raise ValueError("Invalid delivery time")

    return (
        f"CHI to ATL: ${price / 100:.2f}, "
        f"delivery in {eta} day(s)"
    )


# ----------------------------------------------------------
# TEST RUNNER
# ----------------------------------------------------------

def run_test(name, function, base_url):
    try:
        message = function(base_url)
        print(f"[PASS] {name}: {message}")
        return True

    except Exception as error:
        print(f"[FAIL] {name}: {error}")
        return False


# ----------------------------------------------------------
# MAIN FUNCTION
# ----------------------------------------------------------

def main():
    parser = argparse.ArgumentParser(
        description="ParcelPath application smoke test"
    )

    parser.add_argument(
        "base_url",
         nargs="?",
         default=os.environ.get("BASE_URL", ""),
        help="ParcelPath website URL"
    )

    args = parser.parse_args()
    base_url = args.base_url.rstrip("/")

    if not base_url.startswith(("http://", "https://")):
        print("[FAIL] Configuration: Invalid BASE_URL")
        return 1

    print()
    print("=" * 50)
    print(" PARCELPATH APPLICATION SMOKE TEST")
    print("=" * 50)
    print(f"Target: {base_url}")
    print(f"Date: {datetime.now():%Y-%m-%d %H:%M:%S}")
    print()

    tests = [
        ("Homepage", test_homepage),
        ("API Health", test_health),
        ("Distribution Hubs", test_hubs),
        ("Price Quotation", test_quote)
    ]

    passed = 0

    for name, function in tests:
        if run_test(name, function, base_url):
            passed += 1

    failed = len(tests) - passed

    print()
    print("=" * 50)
    print(f"Total tests: {len(tests)}")
    print(f"Passed: {passed}")
    print(f"Failed: {failed}")

    if failed == 0:
        print("OVERALL STATUS: PASS")
        print("=" * 50)
        return 0

    print("OVERALL STATUS: FAIL")
    print("=" * 50)
    return 1


if __name__ == "__main__":
    sys.exit(main())
