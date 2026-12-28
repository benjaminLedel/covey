package settings

import (
	"context"
	"fmt"
	"regexp"
)

// MessengerTelegramToken is the key of the operator's Telegram bot (#987).
// Without one Telegram is not offered.
// #nosec G101 — the key the token is stored under, not the token.
const MessengerTelegramToken = "messenger.telegram_token"

func init() {
	Defaults[MessengerTelegramToken] = ""
	Secrets[MessengerTelegramToken] = true
}

var telegramTokenRe = regexp.MustCompile(`^[0-9]{5,20}:[A-Za-z0-9_-]{30,80}$`)

func validateMessenger(key, value string) error {
	if key == MessengerTelegramToken && value != "" && !telegramTokenRe.MatchString(value) {
		return fmt.Errorf("%w: %s must be the token as @BotFather shows it", ErrInvalid, key)
	}
	return nil
}

// TelegramToken reads the bot's key, empty where none is set.
func (s *Store) TelegramToken(ctx context.Context) (string, error) {
	if set, err := s.SecretSet(ctx, MessengerTelegramToken); err != nil || !set {
		return "", err
	}
	return s.GetSecret(ctx, MessengerTelegramToken)
}
