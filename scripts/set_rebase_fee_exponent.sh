#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import rebase fee model id: " rebase_fee_model_id
read -p "Import exponent (1=linear, 2=quadratic, 3=cubic; use WAD scale e.g. 2000000000000000000 for 2): " param_exponent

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

if [ -z "$rebase_fee_model_id" ]; then
       exit
fi

# Default: quadratic (exponent=2)
if [ -z "${param_exponent}" ]; then
       param_exponent=2000000000000000000
fi

package=`cat $deployments | jq -r ".sudo_core.upgraded_package"`
admin_cap=`cat $deployments | jq -r ".sudo_core.admin_cap"`

update_log=`sui client --client.config $config \
       call --gas-budget $gas_budget \
              --package $package \
              --module model \
              --function set_rebase_fee_exponent \
              --args ${admin_cap} \
                     $rebase_fee_model_id \
                     $param_exponent \
                     `

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

# Save logs in log file
echo "$update_log" > ./logs/set_rebase_fee_exponent_$date_suffix.log

echo $update_log
