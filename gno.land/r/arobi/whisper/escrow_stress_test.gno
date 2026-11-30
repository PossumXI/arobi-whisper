package whisper

import (
	"chain/runtime"
	"strconv"
	"strings"
	"testing"

	"gno.land/p/arobi/assurance"
	pw "gno.land/p/arobi/whisper"
	"gno.land/p/nt/testutils/v0"
	"gno.land/p/nt/uassert/v0"
)

var (
	dave = testutils.TestAddress("whisper-dave")
	erin = testutils.TestAddress("whisper-erin")
)

func setupProPair(cur realm, aAddr address, aEnc, aHandle string, bAddr address, bEnc, bHandle string) {
	testing.SetRealm(testing.NewUserRealm(aAddr))
	sendCoins(0)
	RegisterIdentity(cross(cur), aEnc, "", aHandle, aHandle)
	testing.SetRealm(testing.NewUserRealm(bAddr))
	sendCoins(0)
	RegisterIdentity(cross(cur), bEnc, "", bHandle, bHandle)
	testing.SetRealm(testing.NewUserRealm(aAddr))
	sendCoins(subscriptionPriceUgnot)
	Subscribe(cross(cur))
}

func assertEscrowSolvency(t *testing.T, baseSelfBal, expectedOpenSum int64) {
	var openSum int64
	escrows.Iterate("", "", func(_ string, v any) bool {
		if esc, ok := v.(*pw.EscrowRecord); ok && esc.Status == pw.EscrowOpen {
			openSum += esc.AmountUgnot
		}
		return false
	})
	uassert.Equal(t, expectedOpenSum, openSum)
	uassert.Equal(t, baseSelfBal+openSum+accruedServiceFees, balance(selfAddr))
}

// Verifies exact HTLC timing-pressure boundary:
// - ClaimEscrow succeeds at ExpiryHeight - 1 (SkipHeights(ttl - 1)) with 1% fee split.
// - Premature RefundEscrow aborts at CreatedHeight and at ExpiryHeight - 1.
// - At ExpiryHeight (1 block later), ClaimEscrow aborts and RefundEscrow returns 100% (0% fee).
func TestHTLCClaimLastBlockBoundaryAndImmediatePostExpiryRefund(cur realm, t *testing.T) {
	resetWhisper()
	testing.SetRealm(testing.NewUserRealm(deployer))
	sendCoins(0)
	SetSettlementSink(cross(cur), opaqueVault)
	setupProPair(cur, alice, aliceEnc, "alice_bnd", bob, bobEnc, "bob_bnd")

	// Escrow 1: TTL=5, claimed on exact last valid block (ExpiryHeight - 1).
	secret1 := "last-block-secret-1"
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(10000)
	_, esc1 := SendEscrowMessage(cross(cur), "@bob_bnd", ephPub, nonce24, sampleCT(), commit1, pw.ComputeHashLock(secret1), MinEscrowTTLBlocks)

	testing.SkipHeights(MinEscrowTTLBlocks - 1)
	// Premature refund at ExpiryHeight - 1 must fail.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "has not expired yet", func() { RefundEscrow(cross(cur), esc1) })

	// Last-block claim succeeds.
	bobBefore := balance(bob)
	vaultBefore := balance(opaqueVault)
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.Equal(t, int64(9900), ClaimEscrow(cross(cur), esc1, secret1))
	uassert.Equal(t, bobBefore+9900, balance(bob))
	uassert.Equal(t, vaultBefore+100, balance(opaqueVault))

	// Escrow 2: TTL=5, fails premature refund at height+4, flips at height+5 (ExpiryHeight).
	secret2 := "expiry-boundary-secret-2"
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(25000)
	_, esc2 := SendEscrowMessage(cross(cur), "@bob_bnd", ephPub, nonce24, sampleCT(), commit2, pw.ComputeHashLock(secret2), MinEscrowTTLBlocks)

	// Immediate premature refund at CreatedHeight fails.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "has not expired yet", func() { RefundEscrow(cross(cur), esc2) })

	testing.SkipHeights(MinEscrowTTLBlocks - 1)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "has not expired yet", func() { RefundEscrow(cross(cur), esc2) })

	// Cross ExpiryHeight by advancing 1 block: claim now aborts, refund returns 100%.
	testing.SkipHeights(1)
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow expired at height", func() { ClaimEscrow(cross(cur), esc2, secret2) })

	aliceBefore := balance(alice)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.Equal(t, int64(25000), RefundEscrow(cross(cur), esc2))
	uassert.Equal(t, aliceBefore+25000, balance(alice))
}

// Verifies double-settlement refusals, cross-transition races, wrong-caller guards
// (even with valid preimage), and unknown escrow ID rejections.
func TestHTLCDoubleSettlementAndCrossTransitionRaces(cur realm, t *testing.T) {
	resetWhisper()
	setupProPair(cur, alice, aliceEnc, "alice_race", bob, bobEnc, "bob_race")
	testing.SetRealm(testing.NewUserRealm(charlie))
	sendCoins(0)
	RegisterIdentity(cross(cur), bobEnc2, "", "charlie_race", "Charlie")

	// Escrow A: Claimed -> double claim and post-expiry refund both abort.
	secA := "race-secret-a"
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(10000)
	_, escA := SendEscrowMessage(cross(cur), "@bob_race", ephPub, nonce24, sampleCT(), commit1, pw.ComputeHashLock(secA), 5)

	// Sender (alice) and stranger (charlie) cannot claim even with the valid preimage.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "only recipient", func() { ClaimEscrow(cross(cur), escA, secA) })
	testing.SetRealm(testing.NewUserRealm(charlie))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "only recipient", func() { ClaimEscrow(cross(cur), escA, secA) })

	// Wrong preimage keeps escrow OPEN so recipient can still claim with right preimage.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "invalid hashlock preimage", func() { ClaimEscrow(cross(cur), escA, "wrong-secret") })
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.Equal(t, int64(9900), ClaimEscrow(cross(cur), escA, secA))

	// Double ClaimEscrow aborts.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow is already CLAIMED", func() { ClaimEscrow(cross(cur), escA, secA) })

	// Escrow B: Expired -> recipient/stranger cannot refund; sender refunds once; double refund and late claim abort.
	secB := "race-secret-b"
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(12000)
	_, escB := SendEscrowMessage(cross(cur), "@bob_race", ephPub, nonce24, sampleCT(), commit2, pw.ComputeHashLock(secB), 5)

	testing.SkipHeights(6)
	// Post-expiry refund on already-claimed escA aborts.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow is already CLAIMED", func() { RefundEscrow(cross(cur), escA) })

	// Recipient and stranger cannot refund expired escB.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "only sender", func() { RefundEscrow(cross(cur), escB) })
	testing.SetRealm(testing.NewUserRealm(charlie))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "only sender", func() { RefundEscrow(cross(cur), escB) })

	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.Equal(t, int64(12000), RefundEscrow(cross(cur), escB))
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow is already REFUNDED", func() { RefundEscrow(cross(cur), escB) })
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow is already REFUNDED", func() { ClaimEscrow(cross(cur), escB, secB) })

	// Unknown escrow IDs (0 and out-of-range) abort cleanly.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow not found: 0", func() { ClaimEscrow(cross(cur), 0, secA) })
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.AbortsContains(t, cur, "escrow not found: 999", func() { RefundEscrow(cross(cur), 999) })
}

// Verifies SendEscrowMessage bounds, Pro overage fee path, validation before credit/fee
// side effects, and Pro expiry mid-flight (blocks new escrows while open ones remain settleable).
func TestHTLCEscrowValidationOverageAndProExpiryUnderLoad(cur realm, t *testing.T) {
	resetWhisper()
	setupProPair(cur, alice, aliceEnc, "alice_ov", bob, bobEnc, "bob_ov")

	// Recipient minTip = 5000ugnot; invalid SendEscrowMessage below minTip must NOT burn sender credits.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	SetInboxPolicy(cross(cur), 5000, false)

	idAlice := mustIdentity(alice.String())
	creditsBefore := idAlice.Credits
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(2000)
	uassert.AbortsContains(t, cur, "below recipient min tip", func() {
		SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, "", 10)
	})
	uassert.Equal(t, creditsBefore, idAlice.Credits, "failed validation must not decrement credits")

	// Self-escrow, ttl bounds, and bad hashLockHex reject before credit mutation.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(5000)
	uassert.AbortsContains(t, cur, "cannot create escrow to self", func() {
		SendEscrowMessage(cross(cur), "@alice_ov", ephPub, nonce24, sampleCT(), commit1, "", 10)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(5000)
	uassert.AbortsContains(t, cur, "ttlBlocks out of allowed range", func() {
		SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, "", MinEscrowTTLBlocks-1)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(5000)
	uassert.AbortsContains(t, cur, "ttlBlocks out of allowed range", func() {
		SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, "", MaxEscrowTTLBlocks+1)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(5000)
	uassert.AbortsContains(t, cur, "hashLockHex", func() {
		SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, "not-hex", 10)
	})
	uassert.Equal(t, creditsBefore, idAlice.Credits)

	// Exhaust Pro credits to exercise SendEscrowMessage overage path while Pro subscription is still active.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	SetInboxPolicy(cross(cur), 0, false)
	idAlice.Credits = 0
	feesBefore := accruedServiceFees

	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(MinEscrowUgnot + overageFeeUgnot - 1)
	uassert.AbortsContains(t, cur, "out of credits", func() {
		SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, "", 10)
	})
	uassert.Equal(t, feesBefore, accruedServiceFees, "failed overage must not accrue fees")

	// Valid overage escrow send: deducts overageFeeUgnot (10000), locks 20000ugnot in escrow.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(20000 + overageFeeUgnot)
	_, escOv := SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, pw.ComputeHashLock("ov-sec"), 100)
	uassert.Equal(t, feesBefore+overageFeeUgnot, accruedServiceFees)
	rec := mustEscrow(escOv)
	uassert.Equal(t, int64(20000), rec.AmountUgnot)

	// Open another long-TTL HTLC and a short-TTL HTLC, then expire Pro subscription (SubscriptionPeriodBlocks).
	idAlice.Credits = 10
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(10000)
	_, escShort := SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit2, pw.ComputeHashLock("short-sec"), 10)

	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(10000)
	_, escLong := SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit2, pw.ComputeHashLock("long-sec"), SubscriptionPeriodBlocks+50)

	testing.SkipHeights(SubscriptionPeriodBlocks)
	uassert.Equal(t, TierFree, EffectiveTier("@alice_ov"))

	// Expired Pro blocks new escrow creation, while open escrows remain claimable/refundable.
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(10000)
	uassert.AbortsContains(t, cur, "require an active Pro subscription", func() {
		SendEscrowMessage(cross(cur), "@bob_ov", ephPub, nonce24, sampleCT(), commit1, "", 10)
	})
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.Equal(t, int64(10000), RefundEscrow(cross(cur), escShort))
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.Equal(t, int64(9900), ClaimEscrow(cross(cur), escLong, "long-sec"))
}

// Verifies IsUserCall() enforcement on ClaimEscrow and RefundEscrow against both CodeRealm and MsgRun callers.
func TestClaimAndRefundRefuseCodeRealmAndMsgRunCallers(cur realm, t *testing.T) {
	resetWhisper()
	setupProPair(cur, alice, aliceEnc, "alice_usr", bob, bobEnc, "bob_usr")

	secret := "usercall-secret"
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(5000)
	_, escClaim := SendEscrowMessage(cross(cur), "@bob_usr", ephPub, nonce24, sampleCT(), commit1, pw.ComputeHashLock(secret), 20)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(5000)
	_, escRefund := SendEscrowMessage(cross(cur), "@bob_usr", ephPub, nonce24, sampleCT(), commit2, pw.ComputeHashLock(secret), 5)

	testing.SkipHeights(6)

	badCode := testing.NewCodeRealm("gno.land/r/attacker/caller")
	bobRun := runtime.NewRealm(bob, "gno.land/e/"+bob.String()+"/run")
	aliceRun := runtime.NewRealm(alice, "gno.land/e/"+alice.String()+"/run")

	testing.SetRealm(badCode)
	sendCoins(0)
	uassert.AbortsContains(t, cur, "direct user call", func() { ClaimEscrow(cross(cur), escClaim, secret) })
	testing.SetRealm(badCode)
	sendCoins(0)
	uassert.AbortsContains(t, cur, "direct user call", func() { RefundEscrow(cross(cur), escRefund) })

	testing.SetRealm(bobRun)
	sendCoins(0)
	uassert.AbortsContains(t, cur, "direct user call", func() { ClaimEscrow(cross(cur), escClaim, secret) })
	testing.SetRealm(aliceRun)
	sendCoins(0)
	uassert.AbortsContains(t, cur, "direct user call", func() { RefundEscrow(cross(cur), escRefund) })

	// Legitimate direct user calls still succeed afterwards.
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	uassert.Equal(t, int64(4950), ClaimEscrow(cross(cur), escClaim, secret))
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	uassert.Equal(t, int64(5000), RefundEscrow(cross(cur), escRefund))
}

// High-volume multi-peer stress test (100 staggered HTLC escrows across 4 peers):
// interleaves overlapping TTLs (5..40 blocks), dynamic SetPricing changes, periodic
// CollectServiceFees sweeps, wrong-preimage retries, last-block claims, and expired refunds,
// verifying strict coin solvency (balance == openEscrowSum + accruedServiceFees) at every epoch.
func TestMultiPeerHTLCEscrowTimingStressAndSolvency(cur realm, t *testing.T) {
	resetWhisper()
	baseSelfBal := balance(selfAddr)

	setupProPair(cur, alice, aliceEnc, "alice_st", bob, bobEnc, "bob_st")
	setupProPair(cur, charlie, bobEnc2, "charlie_st", dave, aliceEnc, "dave_st")
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(subscriptionPriceUgnot)
	Subscribe(cross(cur))
	testing.SetRealm(testing.NewUserRealm(erin))
	sendCoins(0)
	RegisterIdentity(cross(cur), bobEnc, "", "erin_st", "Erin")

	type escItem struct {
		id         uint64
		sender     address
		recipient  address
		amount     int64
		feeBps     int64
		secret     string
		expiry     int64
		wantClaim  bool
		claimAt    int64
		leafIdx    uint64
		settled    bool
	}

	const totalEscrows = 100
	ttls := []int64{5, 7, 10, 15, 25, 40}
	items := make([]escItem, 0, totalEscrows)
	var expectedOpen int64

	// Launch 100 HTLC escrows across 25 block steps (4 per step), changing FeeBps mid-flight.
	for i := 0; i < totalEscrows; i++ {
		if i > 0 && i%4 == 0 {
			testing.SkipHeights(1)
		}
		if i == 30 {
			testing.SetRealm(testing.NewUserRealm(deployer))
			sendCoins(0)
			SetPricing(cross(cur), subscriptionPriceUgnot, overageFeeUgnot, 250) // 2.5%
		} else if i == 70 {
			testing.SetRealm(testing.NewUserRealm(deployer))
			sendCoins(0)
			SetPricing(cross(cur), subscriptionPriceUgnot, overageFeeUgnot, 50) // 0.5%
		}

		var sAddr, rAddr address
		var rHandle string
		switch i % 3 {
		case 0:
			sAddr, rAddr, rHandle = alice, bob, "@bob_st"
		case 1:
			sAddr, rAddr, rHandle = bob, charlie, "@charlie_st"
		default:
			sAddr, rAddr, rHandle = charlie, dave, "@dave_st"
		}

		ttl := ttls[i%len(ttls)]
		amt := int64(2000 + (i%10)*1000)
		sec := "stress-sec-" + strconv.Itoa(i)
		hl := pw.ComputeHashLock(sec)

		testing.SetRealm(testing.NewUserRealm(sAddr))
		sendCoins(amt)
		_, escID := SendEscrowMessage(cross(cur), rHandle, ephPub, nonce24, sampleCT(), commit1, hl, ttl)
		rec := mustEscrow(escID)

		wantClaim := (i % 3) != 2 // ~67% claimed (including last-block), ~33% left to expire & refund
		claimAt := rec.ExpiryHeight - 1
		if i%2 == 0 && ttl > 5 {
			claimAt = rec.CreatedHeight + 2
		}
		expectedOpen += amt
		items = append(items, escItem{
			id:        escID,
			sender:    sAddr,
			recipient: rAddr,
			amount:    amt,
			feeBps:    rec.FeeBps,
			secret:    sec,
			expiry:    rec.ExpiryHeight,
			wantClaim: wantClaim,
			claimAt:   claimAt,
			leafIdx:   evidenceAcc.Size() - 1,
		})

		// Settle any escrows whose target claim/refund block has arrived while creation is still running.
		now := runtime.ChainHeight()
		for j := range items {
			it := &items[j]
			if it.settled {
				continue
			}
			if it.wantClaim && now >= it.claimAt && now < it.expiry {
				testing.SetRealm(testing.NewUserRealm(it.recipient))
				sendCoins(0)
				payout := ClaimEscrow(cross(cur), it.id, it.secret)
				expectedFee := (it.amount * it.feeBps) / 10000
				uassert.Equal(t, it.amount-expectedFee, payout)
				expectedOpen -= it.amount
				it.settled = true
			} else if !it.wantClaim && now >= it.expiry {
				testing.SetRealm(testing.NewUserRealm(it.sender))
				sendCoins(0)
				uassert.Equal(t, it.amount, RefundEscrow(cross(cur), it.id))
				expectedOpen -= it.amount
				it.settled = true
			}
		}

		if i%25 == 24 {
			assertEscrowSolvency(t, baseSelfBal, expectedOpen)
			// Sweeping accrued service fees must never touch locked open escrow funds.
			if accruedServiceFees > 0 {
				erinBefore := balance(erin)
				expectedSweep := accruedServiceFees
				testing.SetRealm(testing.NewUserRealm(deployer))
				sendCoins(0)
				swept := CollectServiceFees(cross(cur), erin)
				uassert.Equal(t, expectedSweep, swept)
				uassert.Equal(t, erinBefore+swept, balance(erin))
				assertEscrowSolvency(t, baseSelfBal, expectedOpen)
			}
		}
	}

	// Drain all remaining escrows one block at a time under timing pressure.
	for step := 0; step < 50; step++ {
		now := runtime.ChainHeight()
		pending := 0
		for j := range items {
			it := &items[j]
			if it.settled {
				continue
			}
			pending++
			if it.wantClaim && now >= it.claimAt && now < it.expiry {
				// Probe wrong preimage on one remaining item before claiming cleanly.
				if j%15 == 0 {
					testing.SetRealm(testing.NewUserRealm(it.recipient))
					sendCoins(0)
					uassert.AbortsContains(t, cur, "invalid hashlock preimage", func() {
						ClaimEscrow(cross(cur), it.id, "bad-"+it.secret)
					})
				}
				testing.SetRealm(testing.NewUserRealm(it.recipient))
				sendCoins(0)
				payout := ClaimEscrow(cross(cur), it.id, it.secret)
				expectedFee := (it.amount * it.feeBps) / 10000
				uassert.Equal(t, it.amount-expectedFee, payout)
				expectedOpen -= it.amount
				it.settled = true
			} else if !it.wantClaim && now >= it.expiry {
				testing.SetRealm(testing.NewUserRealm(it.sender))
				sendCoins(0)
				uassert.Equal(t, it.amount, RefundEscrow(cross(cur), it.id))
				expectedOpen -= it.amount
				it.settled = true
			}
		}
		if pending == 0 {
			break
		}
		testing.SkipHeights(1)
	}

	// Every single escrow settled; zero open principals left; final fee sweep leaves exact baseSelfBal.
	uassert.Equal(t, int64(0), expectedOpen)
	assertEscrowSolvency(t, baseSelfBal, 0)
	if accruedServiceFees > 0 {
		testing.SetRealm(testing.NewUserRealm(deployer))
		sendCoins(0)
		CollectServiceFees(cross(cur), erin)
	}
	assertEscrowSolvency(t, baseSelfBal, 0)

	// Verify Render("escrow/<id>") and RFC 6962 inclusion proof on sampled escrows across the 100-escrow batch.
	uassert.Equal(t, uint64(totalEscrows), EscrowCount())
	rendered := Render("escrow/" + strconv.FormatUint(items[0].id, 10))
	uassert.True(t, strings.Contains(rendered, "CLAIMED") || strings.Contains(rendered, "REFUNDED"))
	accSize := AccumulatorSize()
	for _, sampleIdx := range []int{0, 49, 99} {
		it := items[sampleIdx]
		proofStr := ProofForLeaf(it.leafIdx, accSize)
		rec := mustEscrow(it.id)
		openRec := *rec
		openRec.Status = pw.EscrowOpen
		openRec.SettledHeight = 0
		uassert.True(t, VerifyLeafProof(it.leafIdx, accSize, assurance.Hex(openRec.LeafHash()), proofStr))
	}
}
