#!/bin/bash
read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import symbol coin name: " coin
read -p "Import symbol direction (LONG/SHORT): " direction
read -p "Enable open positions (true/false, default: false): " open_enabled
read -p "Enable decrease positions (true/false, default: false): " decrease_enabled
read -p "Enable liquidations (true/false, default: false): " liquidate_enabled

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

if [ -z "$open_enabled" ]; then
       open_enabled=false
else
       open_enabled=true
fi

if [ -z "$decrease_enabled" ]; then
       decrease_enabled=false
else
       decrease_enabled=true
fi

if [ -z "$liquidate_enabled" ]; then
       liquidate_enabled=false
else
       liquidate_enabled=true
fi

package=`cat $deployments | jq -r ".sudo_core.upgraded_package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`
market=`cat $deployments | jq -r ".sudo_core.market"`
coin_module=`cat $deployments | jq -r ".coins.$coin.module"`
pyth_feeder=`cat $deployments | jq -r ".pyth_feeder.feeder.$coin"`

# update symbol status
add_log=`sui client --client.config $config \
       call --gas-budget $gas_budget \
              --package $package \
              --module market \
              --function set_symbol_status \
              --type-args $package::slp::SLP ${coin_module} $package::market::$direction \
              --args ${admin_cap} \
                     $market \
                     $open_enabled \
                     $decrease_enabled \
                     $liquidate_enabled`

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save update symbol status logs in log file
echo "$add_log" > ./logs/update_symbol_status_$date_suffix.log

ok=`echo "$add_log" | grep "Status: Success"`
if [ -n "$ok" ]; then
    echo "Update $deployments finished!"
fi
