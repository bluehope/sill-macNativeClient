**Release a refused drag and explain file request limits (2027-01-01)**

A drag reserves the source on the Host before the file transfer starts. A refusal
after mouse-up could keep the reservation until the 30-second timeout. Send the
existing cancellation with the transfer ID and source. The Host still checks
the owner and source before accepting it, even when the pointer has finished.
Ordinary uploads do not send a drag cancellation.

Distinguish rate and busy responses from a person cancelling a picker. Preserve
the existing limits. Exercise those paths in TransferRecoveryTests. The live
Finder gesture and physical keyboard tests require separate acceptance.
