package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"regexp"
	"strings"
)

var sgtinPattern = regexp.MustCompile("^[0-9A-Fa-f]{24}$")
var errReplacement = errors.New("radio replacement requires confirmation")

// Check the saved pin and HMIPServer's own identity files before radio run
// can update the pin or start an adapter exchange. Restores may lack a pin.
func checkIdentity(root, detected, accepted string) error {
	data, err := os.ReadFile(filepath.Join(root, "var/lib/occulite/hmip-module.json"))
	changed := false
	if err == nil {
		var pin struct {
			SGTIN string `json:"sgtin"`
		}
		if json.Unmarshal(data, &pin) != nil || !sgtinPattern.MatchString(pin.SGTIN) {
			return errors.New("invalid saved HmIP module identity")
		}
		changed = !strings.EqualFold(pin.SGTIN, detected)
	} else if !os.IsNotExist(err) {
		return err
	}

	files, err := os.ReadDir(filepath.Join(root, "etc/config/crRFD/data"))
	if err != nil && !os.IsNotExist(err) {
		return err
	}
	haveAP, known := false, false
	for _, f := range files {
		name := strings.ToUpper(f.Name())
		if len(name) == 27 && strings.HasSuffix(name, ".AP") {
			haveAP = true
			if name[:24] == detected {
				known = true
			}
		}
	}
	if (changed || (haveAP && !known)) && !strings.EqualFold(accepted, detected) {
		return fmt.Errorf("%w: set BMCOND_ACCEPT_SGTIN=%s on radio-init to allow the exchange", errReplacement, detected)
	}
	return nil
}
