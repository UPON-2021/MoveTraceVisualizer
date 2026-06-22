#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 500000000): " gas_budget
read -p "Import the fee rate percent (default: 10): " fee_rate_percent
read -p "Import the fee collector address: " fee_collector

if [ -z "$gas_budget" ]; then
       gas_budget=500000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
if [ -z "$fee_rate_percent" ]; then
       fee_rate_percent=10
fi

if [ -z "$fee_collector" ]; then
       echo "Error: the fee collector address is required"
       exit 1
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

# set fee config
set_fee_log=$(sui client --client.config $config \
       call --gas-budget $gas_budget \
       --package $package \
       --module market \
       --function set_fee_config \
       --type-args $package::slp::SLP \
       --args ${admin_cap} \
       $market \
       ${fee_rate_percent} \
       ${fee_collector})

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save set fee config logs in log file
mkdir -p ./logs
echo "$set_fee_log" > ./logs/set_fee_config_$date_suffix.log

ok=$(echo "$set_fee_log" | grep "Status: Success")
if [ -n "$ok" ]; then
       echo "Successfully set fee config"
       echo "Fee rate percent: $fee_rate_percent"
       echo "Fee collector: $fee_collector"
else
       echo "Failed to set fee config"
       echo "$set_fee_log"
       exit 1
fi

