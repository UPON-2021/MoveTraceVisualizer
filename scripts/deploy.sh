#!/bin/bash

read -p "Import the env name (default: testnet): " env_name
read -p "Import gas budget (default: 1000000000): " gas_budget

if [ -z "$gas_budget" ]; then
       gas_budget=1000000000
fi
if [ -z "$env_name" ]; then
       env_name="testnet"
fi
deployments="../../deployments-$env_name.json"

pyth=$(cat $deployments | jq -r ".pyth_feeder.package")
wormhole=$(cat $deployments | jq -r ".pyth_feeder.wormhole.package")

platform=$(uname)
user_name=$(id -un)

if [ "$platform" == "Darwin" ]; then
       echo "Running on MacOS"
       config="/Users/$user_name/.sui/sui_config/$env_name-client.yaml"
       # update Move.toml
       sed -i '' -e "s/\(published-at\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$wormhole\"/" ../../vendor/wormhole/Move.toml
       sed -i '' -e "s/\(wormhole\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$wormhole\"/" ../../vendor/wormhole/Move.toml
       sed -i '' -e "s/\(wormhole\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$wormhole\"/" ../../vendor/pyth/Move.toml
       sed -i '' -e "s/\(published-at\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$pyth\"/" ../../vendor/pyth/Move.toml
       sed -i '' -e "s/\(pyth\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$pyth\"/" ../../vendor/pyth/Move.toml
       sed -i '' -e "s/\(pyth\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$pyth\"/" ../Move.toml
       sed -i '' -e 's/\(published-at\s*=\s*\)"0x[0-9a-fA-F]\+"/\1"0x0"/' ../Move.toml
       sed -i '' -e 's/\(sudo_core\s*=\s*\)"0x[0-9a-fA-F]\+"/\1"0x0"/' ../Move.toml
else
       echo "Running on non-MacOS"
       config="/root/.sui/sui_config/$env_name-client.yaml"
       # update Move.toml
       sed -i "s/\(published-at\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$wormhole\"/" ../../vendor/wormhole/Move.toml
       sed -i "s/\(wormhole\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$wormhole\"/" ../../vendor/wormhole/Move.toml
       sed -i "s/\(wormhole\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$wormhole\"/" ../../vendor/pyth/Move.toml
       sed -i "s/\(published-at\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$pyth\"/" ../../vendor/pyth/Move.toml
       sed -i "s/\(pyth\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$pyth\"/" ../../vendor/pyth/Move.toml
       sed -i "s/\(pyth\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$pyth\"/" ../Move.toml
       sed -i 's/\(published-at\s*=\s*\)"0x[0-9a-fA-F]\+"/\1"0x0"/' ../Move.toml
       sed -i 's/\(sudo_core\s*=\s*\)"0x[0-9a-fA-F]\+"/\1"0x0"/' ../Move.toml
fi

echo "Configured, proceeding to deployment"

# deploy
deploy_log=$(sui client --client.config $config publish --skip-dependency-verification --gas-budget $gas_budget ../)

# Generate a date timestamp
date_suffix=$(date +"%Y%m%d_%H%M%S")

echo $deploy_log
# Save deploy logs in log file
echo "$deploy_log" > ./logs/deploy_$date_suffix.log

ok=$(echo "$deploy_log" | grep "Status: Success")
if [ -n "$ok" ]; then
       ### grep from object changes

       package=$(echo "$deploy_log" | grep packageId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       if [ "$platform" == "Darwin" ]; then
              # modify field "sudo_core" to $package in Move.toml
              sed -i '' -e "s/\(sudo_core\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$package\"/" ../Move.toml
              # modify field "published-at" to $package in Move.toml
              sed -i '' -e "s/\(published-at\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$package\"/" ../Move.toml
       else
              # modify field "sudo_core" to $package in Move.toml
              sed -i "s/\(sudo_core\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$package\"/" ../Move.toml
              # modify field "published-at" to $package in Move.toml
              sed -i "s/\(published-at\s*=\s*\)\"0x[0-9a-fA-F]\+\"/\1\"$package\"/" ../Move.toml
       fi
       # modify field ".sudo_core.package" in $deployments
       json_content=$(jq ".sudo_core.package = \"$package\"" $deployments)

       # TODO: fix this
       upgrade_cap=$(echo "$deploy_log" | grep "0x2::package::UpgradeCap" -A 1 | grep objectId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.upgrade_cap" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.upgrade_cap = \"$upgrade_cap\"")

       # TODO: fix this
       admin_cap=$(echo "$deploy_log" | grep "$package::admin::AdminCap" -A 1 | grep objectId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.upgrade_cap" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.admin_cap = \"$admin_cap\"")

       # TODO: fix this
       market_id=$(echo "$deploy_log" | grep "$package::market::Market<$package::slp::SLP>" -A 1 | grep objectId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.market.id" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.market = \"${market_id}\"")

       # TODO: fix this
       slp_metadata_id=$(echo "$deploy_log" | grep "0x2::coin::CoinMetadata<$package::slp::SLP>" -A 1 | grep objectId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.slp_metadata.id" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.slp_metadata = \"${slp_metadata_id}\"")

       # TODO: fix this
       fee_model_id=$(echo "$deploy_log" | grep "$package::model::RebaseFeeModel" -A 1 | grep objectId | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.rebase_fee_model.id" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.rebase_fee_model = \"${fee_model_id}\"")

       ### grep from events

       referrals_parent=$(echo "$deploy_log" | grep "referrals_parent" | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.referrals_parent" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.referrals_parent = \"$referrals_parent\"")

       vaults_parent=$(echo "$deploy_log" | grep "vaults_parent" | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.vaults_parent" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.vaults_parent = \"$vaults_parent\"")

       symbols_parent=$(echo "$deploy_log" | grep "symbols_parent" | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.symbols_parent" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.symbols_parent = \"$symbols_parent\"")

       positions_parent=$(echo "$deploy_log" | grep "positions_parent" | awk -F 'String\\("' '{print $2}' | awk -F '"\\)' '{print $1}')
       # modify field ".sudo_core.positions_parent" in $deployments
       json_content=$(echo "$json_content" | jq ".sudo_core.positions_parent = \"$positions_parent\"")

       # clear vaults
       json_content=$(echo "$json_content" | jq ".sudo_core.vaults = {}")
       # clear symbols
       json_content=$(echo "$json_content" | jq ".sudo_core.symbols = {}")

       if [ -n "$json_content" ]; then
              echo "$json_content" | jq . >$deployments
              echo "Update $deployments finished!"
       else
              echo "Update $deployments failed!"
       fi
fi
