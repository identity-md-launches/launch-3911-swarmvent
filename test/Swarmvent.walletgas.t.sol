// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {Swarmvent} from "../src/Swarmvent.sol";
import {WalletGas} from "./utils/WalletGas.sol";

/// @dev Succeeds with its work skipped when gas is short. Here only to show the check can fail.
contract Skipper {
    event Did();

    function act() external {
        if (gasleft() > 200_000) emit Did();
    }
}

/// @notice Each state-changing call does the same at the gas a wallet sends as with gas to spare.
contract SwarmventWalletGasTest is WalletGas {
    uint256 private constant SUPPLY = 1e27;
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant FRESH = address(0xF2E5);

    Swarmvent private token;

    function setUp() public {
        token = new Swarmvent();
        token.transfer(HOLDER, 1_000e18);
    }

    function test_TransferToANewHolder() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(IERC20.transfer, (FRESH, 1e18)));
    }

    /// @dev Clearing a balance earns a refund, so the call needs more gas than it is charged.
    function test_TransferOfAWholeBalance() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(IERC20.transfer, (address(this), 1_000e18)));
    }

    function test_ApproveAndRevoke() public {
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(IERC20.approve, (SPENDER, 1e18)));
        vm.prank(HOLDER);
        token.approve(SPENDER, 1e18);
        assertSameAtWalletGas(HOLDER, address(token), abi.encodeCall(IERC20.approve, (SPENDER, 0)));
    }

    function test_TransferFromWithFiniteAndUnlimitedAllowance() public {
        bytes memory spend = abi.encodeCall(IERC20.transferFrom, (HOLDER, FRESH, 1_000e18));
        vm.prank(HOLDER);
        token.approve(SPENDER, 1_000e18);
        assertSameAtWalletGas(SPENDER, address(token), spend);
        vm.prank(HOLDER);
        token.approve(SPENDER, type(uint256).max);
        assertSameAtWalletGas(SPENDER, address(token), spend);
    }

    function test_TheCheckCatchesACallThatSkips() public {
        Skipper skipper = new Skipper();
        assertFalse(
            sameAtWalletGas(HOLDER, address(skipper), abi.encodeCall(Skipper.act, ())), "the check missed a skip"
        );
    }

    /// @dev Why no call above can skip: reachable code never reads the gas left and never calls out.
    ///      It also has no way to hand control or its storage to other code.
    function test_RuntimeNeverReadsGasOrCallsOut() public view {
        bytes memory code = address(token).code;
        bool reachable = true;
        uint256 checked;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op == 0x5B) reachable = true; // JUMPDEST
            if (op >= 0x60 && op <= 0x7F) {
                i += op - 0x5F; // PUSH data is not code
                continue;
            }
            if (!reachable) continue;
            ++checked;
            assertTrue(op != 0x5A, "GAS");
            assertTrue(op != 0xF0 && op != 0xF5, "CREATE or CREATE2");
            assertTrue(op != 0xF1 && op != 0xFA, "CALL or STATICCALL");
            assertTrue(op != 0xF2 && op != 0xF4, "CALLCODE or DELEGATECALL");
            assertTrue(op != 0xFF, "SELFDESTRUCT");
            // STOP, JUMP, RETURN, REVERT, INVALID
            if (op == 0x00 || op == 0x56 || op == 0xF3 || op == 0xFD || op == 0xFE) reachable = false;
        }
        assertTrue(checked > 200, "the scan read almost nothing");
    }
}
