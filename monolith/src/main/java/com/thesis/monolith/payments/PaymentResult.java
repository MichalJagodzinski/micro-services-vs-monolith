package com.thesis.monolith.payments;

import lombok.AllArgsConstructor;
import lombok.Data;

@Data
@AllArgsConstructor
public class PaymentResult {
    private boolean approved;
    private String transactionId;
    private String reason;

    public static PaymentResult approved(String txId) {
        return new PaymentResult(true, txId, "OK");
    }

    public static PaymentResult declined(String reason) {
        return new PaymentResult(false, null, reason);
    }
}
