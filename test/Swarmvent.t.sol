// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {Swarmvent} from "../src/Swarmvent.sol";
import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";

interface Vm {
    struct Log {
        bytes32[] topics;
        bytes data;
        address emitter;
    }

    function recordLogs() external;
    function getRecordedLogs() external returns (Log[] memory);
    function prank(address sender) external;
    function expectRevert(bytes calldata reason) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract SwarmventTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant SUPPLY = 1e27;
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    Swarmvent private token;

    function setUp() public {
        token = new Swarmvent();
    }

    function test_MetadataAndInitialBalances() public view {
        assert(keccak256(bytes(token.name())) == keccak256("Swarmvent"));
        assert(keccak256(bytes(token.symbol())) == keccak256("SWARMVENT"));
        assert(token.decimals() == 18);
        assert(token.totalSupply() == SUPPLY);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(address(token)) == 0);
        assert(token.balanceOf(HOLDER) == 0);
    }

    function test_Create2EmitsSingleMintToDeployingContract() public {
        vm.recordLogs();
        Swarmvent launched = new Swarmvent{salt: keccak256("Swarmvent")}();
        Vm.Log[] memory logs = vm.getRecordedLogs();

        assert(logs.length == 1);
        assert(logs[0].emitter == address(launched));
        assert(logs[0].topics.length == 3);
        assert(logs[0].topics[0] == IERC20.Transfer.selector);
        assert(logs[0].topics[1] == bytes32(0));
        assert(logs[0].topics[2] == bytes32(uint256(uint160(address(this)))));
        assert(abi.decode(logs[0].data, (uint256)) == SUPPLY);
        assert(launched.balanceOf(address(this)) == SUPPLY);
        assert(launched.totalSupply() == SUPPLY);
    }

    function test_LaunchTransfersAndClaimDeliverExactAmounts() public {
        address distributor = address(0xD157);
        address poolManager = address(0xB001);
        address remainderTo = 0xb978a2eBEa607dB5544E7243d629eaBc08A860e2;
        uint256 swarm = 100_000_000e18;
        uint256 liquidity = 800_000_000e18;
        uint256 remainder = 100_000_000e18;

        assert(token.transfer(distributor, swarm));
        assert(token.transfer(poolManager, liquidity));
        assert(token.transfer(remainderTo, remainder));
        assert(token.balanceOf(address(this)) == 0);
        assert(token.balanceOf(distributor) == swarm);
        assert(token.balanceOf(poolManager) == liquidity);
        assert(token.balanceOf(remainderTo) == remainder);

        vm.prank(distributor);
        assert(token.transfer(HOLDER, swarm));
        assert(token.balanceOf(distributor) == 0);
        assert(token.balanceOf(HOLDER) == swarm);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_DeployerCannotMintAgainOrTakeBackTokens() public {
        assert(token.transfer(HOLDER, SUPPLY));
        (bool minted,) = address(token).call(abi.encodeWithSignature("mint(address,uint256)", address(this), 1));
        assert(!minted);

        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, address(this), 0, 1));
        token.transferFrom(HOLDER, address(this), 1);
        assert(token.balanceOf(HOLDER) == SUPPLY);
        assert(token.balanceOf(address(this)) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_ZeroTransferEmitsEventAndSelfTransferPreservesBalance() public {
        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20.Transfer(address(this), HOLDER, 0);
        assert(token.transfer(HOLDER, 0));
        assert(token.transfer(address(this), SUPPLY));
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(HOLDER) == 0);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_RejectsZeroRecipientAndSpender() public {
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0)));
        token.transfer(address(0), 1);
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InvalidSpender.selector, address(0)));
        token.approve(address(0), 1);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.totalSupply() == SUPPLY);
    }

    function test_InsufficientBalanceRollsBackAllowance() public {
        assert(token.approve(SPENDER, SUPPLY + 1));
        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, address(this), SUPPLY, SUPPLY + 1)
        );
        vm.prank(SPENDER);
        token.transferFrom(address(this), HOLDER, SUPPLY + 1);
        assert(token.allowance(address(this), SPENDER) == SUPPLY + 1);
        assert(token.balanceOf(address(this)) == SUPPLY);
        assert(token.balanceOf(HOLDER) == 0);
    }

    function test_MaxAllowancePersistsUntilRevoked() public {
        assert(token.approve(SPENDER, type(uint256).max));
        vm.prank(SPENDER);
        assert(token.transferFrom(address(this), HOLDER, 1));
        assert(token.allowance(address(this), SPENDER) == type(uint256).max);

        assert(token.approve(SPENDER, 0));
        vm.expectRevert(abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, 0, 1));
        vm.prank(SPENDER);
        token.transferFrom(address(this), HOLDER, 1);
        assert(token.balanceOf(HOLDER) == 1);
        assert(token.balanceOf(address(this)) == SUPPLY - 1);
    }

    function testFuzz_TransfersConserveSupply(uint256 sent, uint256 returned) public {
        sent %= SUPPLY + 1;
        returned %= sent + 1;
        assert(token.transfer(HOLDER, sent));
        assert(token.balanceOf(HOLDER) == sent);
        vm.prank(HOLDER);
        assert(token.transfer(address(this), returned));
        assert(token.balanceOf(HOLDER) == sent - returned);
        assert(token.balanceOf(address(this)) == SUPPLY - sent + returned);
        assert(token.totalSupply() == SUPPLY);
    }

    function testFuzz_DelegatedSpendEnforcesRemainingAllowance(uint256 approved, uint256 spent) public {
        approved %= SUPPLY + 1;
        spent %= approved + 1;
        uint256 remaining = approved - spent;
        vm.expectEmit(true, true, false, true, address(token));
        emit IERC20.Approval(address(this), SPENDER, approved);
        assert(token.approve(SPENDER, approved));
        vm.prank(SPENDER);
        assert(token.transferFrom(address(this), HOLDER, spent));
        assert(token.allowance(address(this), SPENDER) == remaining);

        vm.expectRevert(
            abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, SPENDER, remaining, remaining + 1)
        );
        vm.prank(SPENDER);
        token.transferFrom(address(this), HOLDER, remaining + 1);
        assert(token.allowance(address(this), SPENDER) == remaining);
        assert(token.balanceOf(HOLDER) == spent);
        assert(token.balanceOf(address(this)) == SUPPLY - spent);
        assert(token.totalSupply() == SUPPLY);
    }
}
