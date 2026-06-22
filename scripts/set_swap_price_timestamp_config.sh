#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import max_interval in seconds (e.g. 60): " max_interval

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
if [ -z "$max_interval" ]; then
       echo "max_interval is required"
       exit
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

update_log=`sui client --client.config $config \
       call --gas-budget $gas_budget \
              --package $package \
              --module market \
              --function set_swap_price_timestamp_config \
              --type-args $package::slp::SLP \
              --args ${admin_cap} $market $max_interval \
              `

date_suffix=$(date +"%Y%m%d_%H%M%S")
echo "$update_log" > ./logs/set_swap_price_timestamp_config_$date_suffix.log

echo $update_log
