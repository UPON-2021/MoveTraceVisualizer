#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 500000000): " gas_budget
read -p "Import the collateral coin name: " coin
read -p "Import withdraw amount (u64): " withdraw_amount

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

if [ -z "$withdraw_amount" ]; then
       echo "Error: withdraw amount is required"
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

# withdraw from loss protection vault
withdraw_log=$(sui client --client.config $config \
       call --gas-budget $gas_budget \
       --package $package \
       --module market \
       --function admin_withdraw_from_loss_protection_vault \
       --type-args $package::slp::SLP ${coin_module} \
       --args ${admin_cap} \
       $market \
       ${withdraw_amount})

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save withdraw from loss protection vault logs in log file
mkdir -p ./logs
echo "$withdraw_log" > ./logs/admin_withdraw_from_loss_protection_vault_$date_suffix.log

ok=$(echo "$withdraw_log" | grep "Status: Success")
if [ -n "$ok" ]; then
       echo "Successfully withdrew from loss protection vault"
       echo "Coin: $coin"
       echo "Withdraw amount: $withdraw_amount"
else
       echo "Failed to withdraw from loss protection vault"
       echo "$withdraw_log"
       exit 1
fi

