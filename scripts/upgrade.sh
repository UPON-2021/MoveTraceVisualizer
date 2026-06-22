#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget
read -p "Import sender address (optional, press Enter to skip): " sender
read -p "Import gas coin object ID (optional, press Enter to skip): " gas_coin

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
read -p "Serialize unsigned transaction? (y/N): " serialize_transaction
if [ "$serialize_transaction" = "y" ] || [ "$serialize_transaction" = "Y" ]; then
       serialize_flag="--serialize-unsigned-transaction"
else
       serialize_flag=""
fi

# Generate a date timestamp early for default file names
date_suffix=$(date +"%Y%m%d_%H%M%S")

# If transaction mode, allow specifying an output file
if [ "$serialize_flag" = "--serialize-unsigned-transaction" ]; then
       default_tx_file="./logs/upgrade_tx_$date_suffix.txt"
       read -p "Output transaction to file (default: $default_tx_file): " tx_file
       if [ -z "$tx_file" ]; then
              tx_file="$default_tx_file"
       fi
fi
deployments="../../deployments-$env_name.json"
user_name=$(id -un)

platform=$(uname)

# update Move.toml
if [ "$platform" == "Darwin" ]; then
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
       sed -i '' -e 's/\(sudo_core\s*=\s*\)"0x[0-9a-fA-F]\+"/\1"0x0"/' ../Move.toml
else
       config="/root/.sui/sui_config/$env_name-client.yaml"
       sed -i 's/\(sudo_core\s*=\s*\)"0x[0-9a-fA-F]\+"/\1"0x0"/' ../Move.toml
fi
upgrade_cap=`cat $deployments | jq -r ".sudo_core.upgrade_cap"`

echo "upgrade_cap: $upgrade_cap"

# Build command parts
cmd_parts="sui client --client.config $config upgrade --skip-dependency-verification $serialize_flag --upgrade-capability $upgrade_cap --gas-budget $gas_budget"

if [ -n "$sender" ]; then
       cmd_parts="$cmd_parts --sender $sender"
fi

if [ -n "$gas_coin" ]; then
       cmd_parts="$cmd_parts --gas $gas_coin"
       # Use -- to separate flags from positional arguments when --gas is used
       cmd_parts="$cmd_parts -- ../"
else
       # Add package path at the end
       cmd_parts="$cmd_parts ../"
fi

echo "cmd_parts: $cmd_parts"
# upgrade
upgrade_log=$(eval "$cmd_parts")

# If transaction mode, save the serialized transaction to the chosen file
if [ "$serialize_flag" = "--serialize-unsigned-transaction" ]; then
       # Ensure logs directory exists
       mkdir -p ./logs
       echo "$upgrade_log" > "$tx_file"
       echo "Serialized unsigned transaction written to: $tx_file"
fi

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

echo $upgrade_log
# Save upgrade logs in log file
echo "$upgrade_log" > ./logs/upgrade_log_$date_suffix.log

ok=`echo "$upgrade_log" | grep "Status: Success"`
if [ -n "$ok" ]; then
       # modify field "sudo_core" to $package in Move.toml
       package=`cat $deployments | jq -r ".sudo_core.package"`
       if [ "$platform" == "Darwin" ]; then
              sed -i '' -e "s/\(sudo_core\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$package\"/" ../Move.toml
       else
              sed -i "s/\(sudo_core\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$package\"/" ../Move.toml
       fi
fi
