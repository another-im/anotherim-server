# Copyright (c) 2026 Another Foundation MTÜ. SPDX-License-Identifier: MPL-2.0
# The telephone answers those alone who have a line in the operator's table.
sip_before() {
    grep -q "^ann@" "$state/sip/table/people" || { echo "ann@$DOMAIN - - 1 0" >> "$state/sip/table/people"; sleep 3; }
}
