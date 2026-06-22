#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 500000000): " gas_budget

if [ -z "$gas_budget" ]; then
       gas_budget=500000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi

deployments="../../deployments-$env_name.json"

if [ ! -f "$deployments" ]; then
       echo "Error: $deployments not found"
       exit 1
fi

platform=$(uname)
user_name=$(id -un)

if [ "$platform" == "Darwin" ]; then
       echo "Running on MacOS"
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
else
       echo "Running on non-MacOS"
       config="/root/.sui/sui_config/$env_name-client.yaml"
fi

package=$(cat $deployments | jq -r ".sudo_core.package")
admin_cap=$(cat $deployments | jq -r ".sudo_core.admin_cap")
market=$(cat $deployments | jq -r ".sudo_core.market")

if [ -z "$package" ] || [ "$package" == "null" ]; then
       echo "Error: Missing package in deployments file"
       exit 1
fi

if [ -z "$admin_cap" ] || [ "$admin_cap" == "null" ]; then
       echo "Error: Missing admin_cap in deployments file"
       exit 1
fi

if [ -z "$market" ] || [ "$market" == "null" ]; then
       echo "Error: Missing market in deployments file"
       exit 1
fi

# bump market version
bump_version_log=$(sui client --client.config $config \
       call --gas-budget $gas_budget \
       --package $package \
       --module market \
       --function bump_market_version \
       --type-args $package::slp::SLP \
       --args ${admin_cap} \
       $market)

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save bump market version logs in log file
mkdir -p ./logs
echo "$bump_version_log" > ./logs/bump_market_version_$date_suffix.log

ok=$(echo "$bump_version_log" | grep "Status: Success")
if [ -n "$ok" ]; then
       echo "Successfully bumped market version"
else
       echo "Failed to bump market version"
       echo "$bump_version_log"
       exit 1
fi

