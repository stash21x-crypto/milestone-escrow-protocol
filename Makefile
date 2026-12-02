.PHONY: install build test fmt check clean deploy-local deploy-dry-run

RPC_URL ?= http://127.0.0.1:8545

install:
	forge install

build:
	forge build

test:
	forge test

fmt:
	forge fmt

check: build test

deploy-local:
	forge script script/DeployMilestoneEscrow.s.sol:DeployMilestoneEscrow \
		--rpc-url $(RPC_URL) --private-key $(PRIVATE_KEY) --broadcast

deploy-dry-run:
	forge script script/DeployMilestoneEscrow.s.sol:DeployMilestoneEscrow \
		--rpc-url $(RPC_URL)

clean:
	forge clean
