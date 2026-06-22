#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import the index coin name: " i_coin
read -p "Import the symbol direction (default: LONG): " direction
read -p "Import the collateral coin name: " -a c_coins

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

package=`cat $deployments | jq -r ".sudo_core.upgraded_package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`
market=`cat $deployments | jq -r ".sudo_core.market"`
i_coin_module=`cat $deployments | jq -r ".coins.$i_coin.module"`

for c_coin in ${c_coins[*]}; do
        c_coin_module=`cat $deployments | jq -r ".coins.$c_coin.module"`
        # remove collateral to symbol
        remove_log=`sui client --client.config $config \
                call --gas-budget $gas_budget \
                        --package $package \
                        --module market \
                        --function remove_collateral_from_symbol \
                        --type-args $package::slp::SLP ${c_coin_module} ${i_coin_module} $package::market::$direction \
                        --args ${admin_cap} $market`
        # Generate a date timestamp
        date_suffix=$(date +"%Y%m%d_%H%M%S")

        # Save remove collaterals logs in log file
        echo "$remove_log" > ./logs/remove_collaterals_$date_suffix.log

        ok=`echo "${remove_log}" | grep "Status: Success"`
        if [ -n "$ok" ]; then
                symbol="${direction}_${i_coin}"
                symbol=$(echo "$symbol" | awk '{print tolower($0)}')
                json_content=`jq "(.sudo_core.symbols.$symbol.supported_collaterals) |= map(select(. != \"${c_coin}\"))" $deployments`

                if [ -n "$json_content" ]; then
                        echo "$json_content" | jq . > $deployments
                        echo "Update $deployments finished!"
                else
                        echo "Update $deployments failed!"
                fi
        fi

done
