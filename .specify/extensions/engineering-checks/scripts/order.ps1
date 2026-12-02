# Prints this repo's order setting as JSON, for the workflow's 'if' step. The real-system checks always run before
# merge (they are part of Output Done); Validating, which reads the outcome, always follows merge and release.
@{ beforeMerge = $true } | ConvertTo-Json -Compress
exit 0
