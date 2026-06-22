#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 500000000): " gas_budget
read -p "Import the collateral coin name: " coin
read -p "Import liquidation percentage (u128): " liquidation_percentage
read -p "Import loss percentage (u128): " loss_percentage

if [ -z "$gas_budget" ]; then
       gas_budget=500000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi

if [ -z "$coin" ]; then
       echo "Error: the collateral coin name is required"
       exit 1
fi

if [ -z "$liquidation_percentage" ]; then
       echo "Error: liquidation percentage is required"
       exit 1
fi

if [ -z "$loss_percentage" ]; then
       echo "Error: loss percentage is required"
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
coin_module=$(cat $deployments | jq -r ".coins.$coin.module")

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

if [ -z "$coin_module" ] || [ "$coin_module" == "null" ]; then
       echo "Error: Missing coin module for $coin in deployments file"
       exit 1
fi

# update loss protection vault config
update_log=$(sui client --client.config $config \
       call --gas-budget $gas_budget \
       --package $package \
       --module market \
       --function admin_update_loss_protection_vault_config \
       --type-args $package::slp::SLP ${coin_module} \
       --args ${admin_cap} \
       $market \
       ${liquidation_percentage} \
       ${loss_percentage})

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save update loss protection vault config logs in log file
mkdir -p ./logs
echo "$update_log" > ./logs/admin_update_loss_protection_vault_config_$date_suffix.log

ok=$(echo "$update_log" | grep "Status: Success")
if [ -n "$ok" ]; then
       echo "Successfully updated loss protection vault config"
       echo "Coin: $coin"
       echo "Liquidation percentage: $liquidation_percentage"
       echo "Loss percentage: $loss_percentage"
else
       echo "Failed to update loss protection vault config"
       echo "$update_log"
       exit 1
fi

