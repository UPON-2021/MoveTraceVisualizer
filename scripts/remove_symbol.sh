#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import the index coin name: " coin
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

if [ "$platform" == "Darwin" ]; then
       echo "Running on MacOS"
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
else
       echo "Running on non-MacOS"
       config="/root/.sui/sui_config/$env_name-client.yaml"
fi

if [ -z "$direction" ]; then
       direction="LONG"
fi

package=$(cat $deployments | jq -r ".sudo_core.package")
upgraded_package=$(cat $deployments | jq -r ".sudo_core.upgraded_package")
admin_cap=$(cat $deployments | jq -r ".sudo_core.admin_cap")
market=$(cat $deployments | jq -r ".sudo_core.market")
coin_module=$(cat $deployments | jq -r ".coins.$coin.module")

# add new symbol
add_log=$(sui client --client.config $config \
       call --gas-budget $gas_budget \
       --package $upgraded_package \
       --module market \
       --function admin_remove_symbol_from_bag \
       --type-args $package::slp::SLP ${coin_module} $package::market::$direction \
       --args ${admin_cap} \
       $market)

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save add symbol logs in log file
echo "$add_log" > ./logs/remove_symbol_$date_suffix.log

ok=$(echo "$add_log" | grep "Status: Success")
if [ -n "$ok" ]; then
       symbol="${direction}_${coin}"
       symbol=$(echo "$symbol" | awk '{print tolower($0)}')
       json_content=$(jq ".sudo_core.symbols.$symbol = {}" $deployments)

       if [ -n "$json_content" ]; then
              echo "$json_content" | jq . >$deployments
              echo "Update $deployments finished!"
       else
              echo "Update $deployments failed!"
       fi
fi