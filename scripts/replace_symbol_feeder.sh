#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import the index coin name: " i_coin
read -p "Import the symbol direction (default: LONG): " direction

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
deployments="../../deployments-$env_name.json"
platform=$(uname)
user_name=$(id -un)

if [ -z "$direction" ]; then
       direction="LONG"
fi

if [ "$platform" == "Darwin" ]; then
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
else
       config="/root/.sui/sui_config/$env_name-client.yaml"
fi

package=`cat $deployments | jq -r ".sudo_core.package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`
market=`cat $deployments | jq -r ".sudo_core.market"`
i_coin_module=`cat $deployments | jq -r ".coins.$i_coin.module"`
pyth_feeder=$(cat $deployments | jq -r ".pyth_feeder.feeder.$i_coin")

add_log=`sui client --client.config $config \
        call --gas-budget $gas_budget \
                --package $package \
                --module market \
                --function replace_symbol_feeder \
                --type-args $package::slp::SLP ${i_coin_module} $package::market::$direction \
                --args ${admin_cap} $market $pyth_feeder`
# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save add collaterals logs in log file
echo "$add_log" > ./logs/replace_feeder_$date_suffix.log

ok=`echo "$add_log" | grep "Status: Success"`
if [ -n "$ok" ]; then
    echo "Update pyth feeder finished for $i_coin!"
fi