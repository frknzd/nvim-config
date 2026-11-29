; extends
; Builtin objects are special; true/false/null remain literal constants.
((identifier) @variable.builtin
  (#any-of? @variable.builtin "JSON" "Date" "Math" "console")
  (#set! priority 125))
