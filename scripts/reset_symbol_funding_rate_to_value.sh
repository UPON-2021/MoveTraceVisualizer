#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import the index coin name: " i_coin
read -p "Import the symbol direction (default: LONG): " direction
read -p "Import the funding rate value (u128, e.g., 10000000000000000 for 1%): " value
read -p "Is the funding rate positive? (true/false, default: true): " is_positive

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
if [ -z "$direction" ]; then
       direction="LONG"
fi
if [ -z "$is_positive" ]; then
       is_positive="true"
fi

deployments="../../deployments-$env_name.json"
platform=$(uname)
user_name=$(id -un)

if [ "$platform" == "Darwin" ]; then
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
else
       config="/root/.sui/sui_config/$env_name-client.yaml"
fi

package=`cat $deployments | jq -r ".sudo_core.upgraded_package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`
market=`cat $deployments | jq -r ".sudo_core.market"`
i_coin_module=`cat $deployments | jq -r ".coins.$i_coin.module"`

add_log=`sui client --client.config $config \
        call --gas-budget $gas_budget \
                --package $package \
                --module market \
                --function set_symbol_funding_rate_to_value \
                --type-args $package::slp::SLP ${i_coin_module} $package::market::$direction \
                --args ${admin_cap} $market $value $is_positive`

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save logs in log file
echo "$add_log" > ./logs/set_funding_rate_to_value_$date_suffix.log

ok=`echo "$add_log" | grep "Status: Success"`
if [ -n "$ok" ]; then
    echo "Set funding rate to value finished for $i_coin with value $value (positive: $is_positive)!"
fi