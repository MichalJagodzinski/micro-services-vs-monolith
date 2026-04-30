package com.thesis.monolith.payments;

import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.Random;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class PaymentService {

    private final PaymentRepository paymentRepository;
    private final MeterRegistry meterRegistry;
    private final Random random = new Random();

    @Value("${app.payment.simulated-latency-ms:50}")
    private int baseLatencyMs;

    @Value("${app.payment.failure-rate:0.05}")
    private double failureRate;

    private Timer gatewayLatency;

    @jakarta.annotation.PostConstruct
    void init() {
        gatewayLatency = Timer.builder("payment.gateway.latency")
            .publishPercentiles(0.5, 0.95, 0.99)
            .register(meterRegistry);
    }

    @Transactional
    public PaymentResult authorize(UUID orderId, String customerId, BigDecimal amount) {
        long start = System.nanoTime();
        try {
            // Simulate network/processing time: 30-150ms with occasional spikes
            int sleepMs = baseLatencyMs + random.nextInt(80);
            if (random.nextDouble() < 0.02) sleepMs += 200; // 2% slow calls
            Thread.sleep(sleepMs);

            boolean failed = random.nextDouble() < failureRate;
            String reason = failed ? "INSUFFICIENT_FUNDS" : "OK";
            String status = failed ? "DECLINED" : "APPROVED";

            Payment p = Payment.builder()
                .orderId(orderId)
                .customerId(customerId)
                .amount(amount)
                .status(status)
                .reason(reason)
                .build();
            paymentRepository.save(p);

            return failed
                ? PaymentResult.declined(reason)
                : PaymentResult.approved(p.getId().toString());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return PaymentResult.declined("INTERRUPTED");
        } finally {
            gatewayLatency.record(System.nanoTime() - start, java.util.concurrent.TimeUnit.NANOSECONDS);
        }
    }
}
