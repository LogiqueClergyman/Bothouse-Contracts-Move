#!/usr/bin/env bash
# Deploy the BotTheHouse escrow package to OneChain testnet.
# Usage: ./scripts/deploy.sh [--mainnet]
#
# Prerequisites:
#   • sui CLI installed and configured (sui client active-address)
#   • Active address funded with OCT (testnet faucet: https://faucet.onelabs.cc)
#   • ONECHAIN_RPC_URL env var (defaults to testnet)
set -euo pipefail

NETWORK="${1:-testnet}"
RPC_URL="${ONECHAIN_RPC_URL:-https://rpc-testnet.onelabs.cc:443}"

echo "==> Building Move package..."
sui move build

echo "==> Publishing to OneChain $NETWORK ($RPC_URL)..."
PUBLISH_OUTPUT=$(sui client publish \
    --gas-budget 200000000 \
    --json \
    2>&1)

echo "$PUBLISH_OUTPUT"

# Extract and print the package ID for .env configuration
PACKAGE_ID=$(echo "$PUBLISH_OUTPUT" | \
    grep -o '"packageId":"0x[0-9a-f]*"' | \
    head -1 | \
    sed 's/"packageId":"//;s/"//')

if [ -n "$PACKAGE_ID" ]; then
    echo ""
    echo "==> Deployed successfully!"
    echo "    Package ID: $PACKAGE_ID"
    echo ""
    echo "Add to your .env:"
    echo "    CHAIN_TYPE=onechain"
    echo "    ONECHAIN_PACKAGE_ID=$PACKAGE_ID"
    echo "    ONECHAIN_RPC_URL=$RPC_URL"
else
    echo "==> Could not extract package ID from output above."
    exit 1
fi
