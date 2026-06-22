#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import vault coin name: " coin
read -p "Import vault weight: (default: 1000000000000000000): " weight
read -p "Import max price interval in seconds (default: 90): " max_interval
read -p "Import max price confidence (default: 18446744073709551615): " max_price_confidence
read -p "Import param multiplier (default: 1000000000000000): " param_multiplier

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

if [ -z "$weight" ]; then
       weight=1000000000000000000
fi
if [ -z "${max_interval}" ]; then
       max_interval=90
fi
if [ -z "${max_price_confidence}" ]; then
       max_price_confidence=18446744073709551615
fi
if [ -z "${param_multiplier}" ]; then
    param_multiplier=1000000000000000
fi

package=`cat $deployments | jq -r ".sudo_core.package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`
market=`cat $deployments | jq -r ".sudo_core.market"`
coin_module=`cat $deployments | jq -r ".coins.$coin.module"`
coin_metadata=`cat $deployments | jq -r ".coins.$coin.metadata"`
pyth_feeder=`cat $deployments | jq -r ".pyth_feeder.feeder.$coin"`

# add new vault
add_log=`sui client --client.config $config \
       call --gas-budget $gas_budget \
              --package $package \
              --module market \
              --function add_new_vault_v1_1 \
              --type-args $package::slp::SLP ${coin_module} \
              --args ${admin_cap} \
                     $market \
                     $weight \
                     ${max_interval} \
                     ${max_price_confidence} \
                     ${coin_metadata} \
                     ${pyth_feeder} \
                     ${param_multiplier}`

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save add vault logs in log file
echo "$add_log" > ./logs/add_vault_$date_suffix.log

ok=`echo "$add_log" | grep "Status: Success"`
if [ -n "$ok" ]; then

       # this find and set doesn't work, manually add from log
       fee_model=`echo "${add_log}" | grep "$package::model::ReservingFeeModel" -A 1 | grep objectId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}'`

       echo "$fee_model"
       json_content=`jq ".sudo_core.vaults.$coin.weight = \"$weight\"" $deployments`
       json_content=`echo "$json_content" | jq ".sudo_core.vaults.$coin.reserving_fee_model = \"${fee_model}\""`

       if [ -n "$json_content" ]; then
              echo "$json_content" | jq . > $deployments
              echo "Update $deployments finished!"
       else
              echo "Update $deployments failed!"
       fi
fi
