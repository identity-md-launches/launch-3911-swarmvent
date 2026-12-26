// SPDX-License-Identifier: MIT
pragma solidity 0.8.26;

import {IERC20} from "@openzeppelin/contracts/token/ERC20/IERC20.sol";
import {IERC20Metadata} from "@openzeppelin/contracts/token/ERC20/extensions/IERC20Metadata.sol";
import {IERC20Errors} from "@openzeppelin/contracts/interfaces/draft-IERC6093.sol";
import {Swarmvent} from "../src/Swarmvent.sol";
import {MiniVm, Test} from "./utils/MiniTest.sol";

/// @dev Deploys the token and hands out the whole supply in one call, as the factory does.
contract LaunchInOneCall {
    uint256 public mintedToMe;

    function launch(bytes32 salt, address[] calldata to, uint256[] calldata amounts)
        external
        returns (Swarmvent token)
    {
        token = new Swarmvent{salt: salt}();
        mintedToMe = token.balanceOf(address(this));
        for (uint256 i; i < to.length; ++i) {
            require(token.transfer(to[i], amounts[i]), "transfer returned false");
        }
    }
}

/// @notice Edge and failure cases. Every failing call goes through `_refused`, which requires the
///         exact revert data and that no balance, allowance or supply moved.
contract SwarmventEdgesTest is Test {
    uint256 private constant SUPPLY = 1e27;
    uint256 private constant MAX = type(uint256).max;
    address private constant HOLDER = address(0xA11CE);
    address private constant SPENDER = address(0xB0B);
    address private constant OTHER = address(0x07E5);

    Swarmvent private token;

    function setUp() public {
        token = new Swarmvent();
    }

    // ---------------------------------------------------------------- creation

    /// @dev The supply goes to the creating contract, never to the wallet that signed, and it can
    ///      all be forwarded inside the creating transaction.
    function test_LaunchInOneTransaction() public {
        LaunchInOneCall factory = new LaunchInOneCall();
        address[] memory to = new address[](3);
        uint256[] memory amounts = new uint256[](3);
        (to[0], amounts[0]) = (address(0xD157), SUPPLY / 10);
        (to[1], amounts[1]) = (address(0xB001), SUPPLY / 10 * 8);
        (to[2], amounts[2]) = (OTHER, SUPPLY / 10);

        vm.prank(HOLDER, HOLDER);
        Swarmvent launched = factory.launch(keccak256("launch"), to, amounts);

        assertEq(factory.mintedToMe(), SUPPLY, "the creator did not receive the whole supply");
        assertEq(launched.balanceOf(address(factory)), 0, "the creator kept something");
        assertEq(launched.balanceOf(HOLDER), 0, "the signing wallet received tokens");
        for (uint256 i; i < to.length; ++i) {
            assertEq(launched.balanceOf(to[i]), amounts[i], "a share arrived short");
        }
        assertEq(launched.totalSupply(), SUPPLY, "supply");
    }

    function test_EachDeploymentHasItsOwnBooks() public {
        vm.prank(HOLDER);
        Swarmvent second = new Swarmvent();
        assertEq(second.balanceOf(HOLDER), SUPPLY, "second token's deployer");
        assertEq(second.balanceOf(address(this)), 0, "first deployer holds the second token");
        assertEq(token.balanceOf(HOLDER), 0, "second deployer holds the first token");
    }

    /// @dev ETH would be stuck: the token has no way to send it out.
    function test_RefusesEtherAtCreationAndAfter() public {
        vm.deal(address(this), 10 ether);
        bytes memory code = type(Swarmvent).creationCode;
        address created;
        assembly ("memory-safe") {
            created := create(1, add(code, 32), mload(code))
        }
        assertEq(created, address(0), "created while holding ether");

        (bool ok,) = address(token).call{value: 1}("");
        assertFalse(ok, "accepted plain ether");
        (ok,) = address(token).call{value: 1}(abi.encodeCall(IERC20.transfer, (HOLDER, 1)));
        assertFalse(ok, "accepted ether with a transfer");
        assertEq(address(token).balance, 0, "ether stuck in the token");
        assertEq(token.balanceOf(HOLDER), 0, "the refused transfer moved tokens");
    }

    // ---------------------------------------------------------------- what can be called

    /// @dev Reads the dispatcher in the deployed code, so a mint, burn, pause or owner function under
    ///      any name fails here, not only one whose name a test thought to try.
    function test_OnlyTheNineErc20FunctionsExist() public view {
        bytes4[9] memory known = [
            IERC20Metadata.name.selector,
            IERC20Metadata.symbol.selector,
            IERC20Metadata.decimals.selector,
            IERC20.totalSupply.selector,
            IERC20.balanceOf.selector,
            IERC20.allowance.selector,
            IERC20.transfer.selector,
            IERC20.approve.selector,
            IERC20.transferFrom.selector
        ];
        uint256 seen; // one bit for each known selector
        bytes memory code = address(token).code;
        for (uint256 i; i < code.length; ++i) {
            uint8 op = uint8(code[i]);
            if (op < 0x60 || op > 0x7F) continue;
            uint256 width = op - 0x5F;
            // PUSH4 (PUSH3 for a selector starting with a zero byte) then EQ: a dispatcher entry.
            if ((width == 3 || width == 4) && i + width + 1 < code.length && code[i + width + 1] == 0x14) {
                uint32 selector;
                for (uint256 j = 1; j <= width; ++j) {
                    selector = (selector << 8) | uint8(code[i + j]);
                }
                bool found;
                for (uint256 k; k < known.length; ++k) {
                    if (known[k] == bytes4(selector)) {
                        found = true;
                        seen |= 1 << k;
                    }
                }
                assertTrue(found, "the token has a function that is not ERC-20");
            }
            i += width;
        }
        assertEq(seen, (1 << known.length) - 1, "the scan missed a known function");
    }

    function test_RefusesEmptyShortAndMalformedCalldata() public {
        _refused(HOLDER, "", "");
        _refused(HOLDER, hex"a9059c", "");
        // No amount.
        _refused(address(this), abi.encodeWithSelector(IERC20.transfer.selector, HOLDER), "");
        // One byte short, the shape of the old short-address attack.
        bytes memory short = abi.encodeCall(IERC20.transfer, (HOLDER, 256));
        assembly ("memory-safe") {
            mstore(short, sub(mload(short), 1))
        }
        _refused(address(this), short, "");
        // Bits set above the 160 an address has.
        uint256 dirty = uint256(uint160(HOLDER)) | (1 << 160);
        _refused(address(this), abi.encodeWithSelector(IERC20.transfer.selector, dirty, 1), "");
        _refused(address(this), abi.encodeWithSelector(IERC20.approve.selector, dirty, 1), "");
        _refused(address(this), abi.encodeWithSelector(IERC20.transferFrom.selector, dirty, HOLDER, 0), "");
    }

    // ---------------------------------------------------------------- transfer

    function test_TransferRefusesOneMoreThanTheBalance() public {
        token.transfer(HOLDER, 5);
        _refused(HOLDER, abi.encodeCall(IERC20.transfer, (OTHER, 6)), _noBalance(HOLDER, 5, 6));
        _refused(HOLDER, abi.encodeCall(IERC20.transfer, (HOLDER, 6)), _noBalance(HOLDER, 5, 6));
        _refused(HOLDER, abi.encodeCall(IERC20.transfer, (OTHER, MAX)), _noBalance(HOLDER, 5, MAX));
        _refused(OTHER, abi.encodeCall(IERC20.transfer, (HOLDER, 1)), _noBalance(OTHER, 0, 1));
        // The exact balance still goes through, and then there is nothing left to send.
        vm.prank(HOLDER);
        assertTrue(token.transfer(OTHER, 5), "exact balance refused");
        _refused(HOLDER, abi.encodeCall(IERC20.transfer, (OTHER, 1)), _noBalance(HOLDER, 0, 1));
    }

    /// @dev Sending to the zero address is not a hidden burn, even for nothing.
    function test_ZeroAddressIsRefusedEverywhere() public {
        bytes memory badReceiver = abi.encodeWithSelector(IERC20Errors.ERC20InvalidReceiver.selector, address(0));
        bytes memory badApprover = abi.encodeWithSelector(IERC20Errors.ERC20InvalidApprover.selector, address(0));
        _refused(address(this), abi.encodeCall(IERC20.transfer, (address(0), 0)), badReceiver);
        _refused(address(this), abi.encodeCall(IERC20.transfer, (address(0), SUPPLY)), badReceiver);
        _refused(
            address(this),
            abi.encodeCall(IERC20.approve, (address(0), 0)),
            abi.encodeWithSelector(IERC20Errors.ERC20InvalidSpender.selector, address(0))
        );
        // Nobody can draw on the zero address: not for an amount, and not for zero.
        _refused(SPENDER, abi.encodeCall(IERC20.transferFrom, (address(0), SPENDER, 1)), _noAllowance(SPENDER, 0, 1));
        _refused(SPENDER, abi.encodeCall(IERC20.transferFrom, (address(0), SPENDER, 0)), badApprover);
        // A spender cannot use one either, and keeps the allowance.
        token.approve(SPENDER, 7);
        _refused(SPENDER, abi.encodeCall(IERC20.transferFrom, (address(this), address(0), 7)), badReceiver);
    }

    /// @dev Tokens sent to the token itself are gone from circulation and still counted.
    function test_NothingTakesBackTokensSentToTheTokenItself() public {
        token.transfer(address(token), 3);
        assertEq(token.balanceOf(address(token)), 3, "arrived short");
        assertEq(token.totalSupply(), SUPPLY, "supply");
        _refused(
            address(this),
            abi.encodeCall(IERC20.transferFrom, (address(token), address(this), 1)),
            _noAllowance(address(this), 0, 1)
        );
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_TransferMovesExactlyTheAmountAndNothingElse(address to, uint256 held, uint256 amount) public {
        if (to == address(0) || to == HOLDER || to == address(this)) to = OTHER;
        held = bound(held, 0, SUPPLY);
        amount = bound(amount, 0, held);
        token.transfer(HOLDER, held);

        vm.recordLogs();
        vm.prank(HOLDER);
        assertTrue(token.transfer(to, amount), "returned false");
        _onlyTransferLogged(HOLDER, to, amount);

        assertEq(token.balanceOf(HOLDER), held - amount, "sender");
        assertEq(token.balanceOf(to), amount, "recipient");
        assertEq(token.balanceOf(address(this)), SUPPLY - held, "bystander");
        assertEq(token.totalSupply(), SUPPLY, "supply");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_SelfTransferChangesNothing(uint256 held, uint256 amount) public {
        held = bound(held, 0, SUPPLY);
        amount = bound(amount, 0, held);
        token.transfer(HOLDER, held);
        vm.recordLogs();
        vm.prank(HOLDER);
        assertTrue(token.transfer(HOLDER, amount), "returned false");
        _onlyTransferLogged(HOLDER, HOLDER, amount);
        assertEq(token.balanceOf(HOLDER), held, "a self-transfer changed the balance");
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_TransferAboveTheBalanceIsRefused(uint256 held, uint256 amount) public {
        held = bound(held, 0, SUPPLY);
        amount = bound(amount, held + 1, MAX);
        token.transfer(HOLDER, held);
        _refused(HOLDER, abi.encodeCall(IERC20.transfer, (OTHER, amount)), _noBalance(HOLDER, held, amount));
    }

    // ---------------------------------------------------------------- allowance

    function test_ApproveReplacesAndEmits() public {
        uint256[5] memory amounts = [uint256(5), 3, MAX, SUPPLY + 1, 0];
        for (uint256 i; i < amounts.length; ++i) {
            vm.recordLogs();
            vm.prank(HOLDER); // holds nothing: approving more than one holds is allowed
            assertTrue(token.approve(SPENDER, amounts[i]), "returned false");
            _onlyLogged(IERC20.Approval.selector, HOLDER, SPENDER, amounts[i]);
            assertEq(token.allowance(HOLDER, SPENDER), amounts[i], "not replaced");
        }
        assertEq(token.balanceOf(SPENDER), 0, "approving moved tokens");
    }

    /// @dev An allowance belongs to one owner and one spender, in that direction.
    function test_AnAllowanceWorksForNobodyElse() public {
        token.transfer(HOLDER, 10);
        token.transfer(SPENDER, 10);
        vm.prank(HOLDER);
        token.approve(SPENDER, 10);
        bytes memory take = abi.encodeCall(IERC20.transferFrom, (HOLDER, OTHER, 1));
        _refused(OTHER, take, _noAllowance(OTHER, 0, 1));
        _refused(address(this), take, _noAllowance(address(this), 0, 1));
        _refused(HOLDER, abi.encodeCall(IERC20.transferFrom, (SPENDER, HOLDER, 1)), _noAllowance(HOLDER, 0, 1));
        // The owner needs one too when going through transferFrom.
        _refused(HOLDER, take, _noAllowance(HOLDER, 0, 1));
    }

    /// @dev Only the maximum is unlimited. One less is an ordinary allowance and is spent.
    function test_OneBelowTheMaximumIsFinite() public {
        token.approve(SPENDER, MAX - 1);
        vm.prank(SPENDER);
        token.transferFrom(address(this), HOLDER, 1);
        assertEq(token.allowance(address(this), SPENDER), MAX - 2, "a finite allowance was not spent");
        _refused(
            SPENDER,
            abi.encodeCall(IERC20.transferFrom, (address(this), HOLDER, MAX)),
            _noAllowance(SPENDER, MAX - 2, MAX)
        );
    }

    function test_AnUnlimitedAllowanceIsStillLimitedByTheBalance() public {
        token.transfer(HOLDER, 5);
        vm.prank(HOLDER);
        token.approve(SPENDER, MAX);
        _refused(SPENDER, abi.encodeCall(IERC20.transferFrom, (HOLDER, OTHER, 6)), _noBalance(HOLDER, 5, 6));
        _refused(SPENDER, abi.encodeCall(IERC20.transferFrom, (HOLDER, OTHER, MAX)), _noBalance(HOLDER, 5, MAX));
    }

    /// @dev A transfer back to the owner moves nothing but still uses the allowance up.
    function test_TransferFromOwnerToOwnerSpendsTheAllowance() public {
        token.approve(SPENDER, 5);
        vm.prank(SPENDER);
        assertTrue(token.transferFrom(address(this), address(this), 5), "returned false");
        assertEq(token.balanceOf(address(this)), SUPPLY, "balance changed");
        assertEq(token.allowance(address(this), SPENDER), 0, "allowance not spent");
        _refused(
            SPENDER, abi.encodeCall(IERC20.transferFrom, (address(this), address(this), 1)), _noAllowance(SPENDER, 0, 1)
        );
    }

    /// @dev Zero needs no allowance, moves nothing and leaves the allowance alone.
    function test_AnyoneMayTransferFromZero() public {
        vm.recordLogs();
        vm.prank(OTHER);
        assertTrue(token.transferFrom(address(this), HOLDER, 0), "returned false");
        _onlyTransferLogged(address(this), HOLDER, 0);
        assertEq(token.balanceOf(address(this)), SUPPLY, "owner");
        assertEq(token.balanceOf(HOLDER), 0, "recipient");
        assertEq(token.allowance(address(this), OTHER), 0, "allowance");
    }

    /// @dev Two partial spends use exactly what was approved, and each logs one Transfer only.
    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_PartialSpendsUseUpTheAllowance(uint256 approved, uint256 first) public {
        approved = bound(approved, 0, SUPPLY);
        first = bound(first, 0, approved);
        token.approve(SPENDER, approved);
        uint256[2] memory parts = [first, approved - first];
        for (uint256 i; i < 2; ++i) {
            vm.recordLogs();
            vm.prank(SPENDER);
            assertTrue(token.transferFrom(address(this), HOLDER, parts[i]), "returned false");
            _onlyTransferLogged(address(this), HOLDER, parts[i]);
        }
        assertEq(token.allowance(address(this), SPENDER), 0, "allowance left over");
        assertEq(token.balanceOf(HOLDER), approved, "recipient");
        assertEq(token.balanceOf(SPENDER), 0, "the spender kept something");
        _refused(SPENDER, abi.encodeCall(IERC20.transferFrom, (address(this), HOLDER, 1)), _noAllowance(SPENDER, 0, 1));
    }

    /// forge-config: default.fuzz.runs = 1000
    function testFuzz_SpendAboveTheAllowanceIsRefused(uint256 approved, uint256 amount) public {
        approved = bound(approved, 0, MAX - 1);
        amount = bound(amount, approved + 1, MAX);
        token.approve(SPENDER, approved);
        _refused(
            SPENDER,
            abi.encodeCall(IERC20.transferFrom, (address(this), SPENDER, amount)),
            _noAllowance(SPENDER, approved, amount)
        );
    }

    // ---------------------------------------------------------------- helpers

    function _noBalance(address from, uint256 held, uint256 needed) private pure returns (bytes memory) {
        return abi.encodeWithSelector(IERC20Errors.ERC20InsufficientBalance.selector, from, held, needed);
    }

    function _noAllowance(address spender, uint256 allowed, uint256 needed) private pure returns (bytes memory) {
        return abi.encodeWithSelector(IERC20Errors.ERC20InsufficientAllowance.selector, spender, allowed, needed);
    }

    /// @dev Everything these tests' accounts can hold or approve, hashed.
    function _books() private view returns (bytes32 books) {
        address[6] memory who = [address(this), HOLDER, SPENDER, OTHER, address(token), address(0)];
        books = bytes32(token.totalSupply());
        for (uint256 i; i < who.length; ++i) {
            books = keccak256(abi.encode(books, token.balanceOf(who[i])));
            for (uint256 j; j < who.length; ++j) {
                books = keccak256(abi.encode(books, token.allowance(who[i], who[j])));
            }
        }
    }

    function _refused(address from, bytes memory data, bytes memory reason) private {
        bytes32 before = _books();
        vm.prank(from);
        (bool ok, bytes memory returned) = address(token).call(data);
        assertFalse(ok, "the call should have been refused");
        assertEq(returned, reason, "refused for another reason");
        assertEq(_books(), before, "a refused call changed the books");
    }

    function _onlyTransferLogged(address from, address to, uint256 amount) private {
        _onlyLogged(IERC20.Transfer.selector, from, to, amount);
    }

    function _onlyLogged(bytes32 topic, address a, address b, uint256 amount) private {
        MiniVm.Log[] memory logs = vm.getRecordedLogs();
        assertEq(logs.length, 1, "not exactly one event");
        assertEq(logs[0].emitter, address(token), "emitter");
        assertEq(logs[0].topics.length, 3, "topics");
        assertEq(logs[0].topics[0], topic, "event");
        assertEq(logs[0].topics[1], bytes32(uint256(uint160(a))), "first address");
        assertEq(logs[0].topics[2], bytes32(uint256(uint160(b))), "second address");
        assertEq(logs[0].data, abi.encode(amount), "amount");
    }
}
