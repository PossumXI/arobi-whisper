package whisper

import (
	"strings"
	"testing"

	"gno.land/p/nt/uassert/v0"
)

// A recipient reads its sealed messages from the chain: InboxIDs lists them newest first, Envelope returns each one's
// ciphertext and opening fields plus its accumulator leaf, and an unknown id is refused.
func TestRecipientReadsSealedEnvelopesFromChain(cur realm, t *testing.T) {
	resetWhisper()
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	RegisterIdentity(cross(cur), aliceEnc, "", "@alice_read", "Alice")
	testing.SetRealm(testing.NewUserRealm(bob))
	sendCoins(0)
	RegisterIdentity(cross(cur), bobEnc, "", "@bob_read", "Bob")

	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	first := SendMessage(cross(cur), "@bob_read", ephPub, nonce24, sampleCT(), commit1)
	testing.SetRealm(testing.NewUserRealm(alice))
	sendCoins(0)
	second := SendMessage(cross(cur), "@bob_read", ephPub, nonce24, sampleCT(), commit2)

	uassert.Equal(t, "2,1", InboxIDs("@bob_read", 10))
	uassert.Equal(t, "2", InboxIDs(bob.String(), 1))
	uassert.Equal(t, "", InboxIDs("@nobody", 10))

	env := Envelope(second)
	uassert.True(t, strings.Contains(env, `"id":2`))
	uassert.True(t, strings.Contains(env, `"to":"`+bob.String()+`"`))
	uassert.True(t, strings.Contains(env, `"from":"`+alice.String()+`"`))
	uassert.True(t, strings.Contains(env, `"ciphertextB64":"`+sampleCT()+`"`))
	uassert.True(t, strings.Contains(env, `"commitmentHex":"`+commit2+`"`))
	uassert.True(t, strings.Contains(env, `"leafHex":"`+MessageLeafHex(second)+`"`))
	uassert.True(t, strings.Contains(Envelope(first), `"commitmentHex":"`+commit1+`"`))
	uassert.PanicsContains(t, cur, "no message", func() { Envelope(9) })
}
