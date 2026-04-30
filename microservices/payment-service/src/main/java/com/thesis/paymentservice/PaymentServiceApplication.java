package com.thesis.paymentservice;

import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import jakarta.persistence.*;
import jakarta.validation.constraints.*;
import lombok.*;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.http.HttpStatus;
import org.springframework.http.ResponseEntity;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.Map;
import java.util.Random;
import java.util.UUID;

@SpringBootApplication
public class PaymentServiceApplication {
    public static void main(String[] args) {
        SpringApplication.run(PaymentServiceApplication.class, args);
    }
}

@Entity
@Table(name = "payments")
@Data
@NoArgsConstructor
@AllArgsConstructor
@Builder
class Payment {
    @Id
    @GeneratedValue(strategy = GenerationType.UUID)
    private UUID id;

    @Column(nullable = false)
    private UUID orderId;

    @Column(nullable = false)
    private String customerId;

    @Column(nullable = false, precision = 12, scale = 2)
    private BigDecimal amount;

    @Column(nullable = false, length = 20)
    private String status;

    @Column
    private String reason;

    @Column(nullable = false)
    private Instant createdAt;

    @PrePersist
    void onCreate() { if (createdAt == null) createdAt = Instant.now(); }
}

interface PaymentRepository extends JpaRepository<Payment, UUID> {}

@org.springframework.stereotype.Service
@RequiredArgsConstructor
@lombok.extern.slf4j.Slf4j
class PaymentDomainService {
    private final PaymentRepository paymentRepository;
    private final MeterRegistry meterRegistry;
    private final Random random = new Random();
    private Timer gatewayLatency;

    @org.springframework.beans.factory.annotation.Value("${app.payment.simulated-latency-ms:50}")
    private int baseLatencyMs;

    @org.springframework.beans.factory.annotation.Value("${app.payment.failure-rate:0.05}")
    private double failureRate;

    @jakarta.annotation.PostConstruct
    void init() {
        gatewayLatency = Timer.builder("payment.gateway.latency")
            .publishPercentiles(0.5, 0.95, 0.99).register(meterRegistry);
    }

    @Transactional
    public Payment process(UUID orderId, String customerId, BigDecimal amount) {
        long start = System.nanoTime();
        try {
            int sleepMs = baseLatencyMs + random.nextInt(80);
            if (random.nextDouble() < 0.02) sleepMs += 200;
            Thread.sleep(sleepMs);

            boolean failed = random.nextDouble() < failureRate;
            String reason = failed ? "INSUFFICIENT_FUNDS" : "OK";
            String status = failed ? "DECLINED" : "APPROVED";

            return paymentRepository.save(Payment.builder()
                .orderId(orderId).customerId(customerId).amount(amount)
                .status(status).reason(reason).build());
        } catch (InterruptedException e) {
            Thread.currentThread().interrupt();
            return paymentRepository.save(Payment.builder()
                .orderId(orderId).customerId(customerId).amount(amount)
                .status("DECLINED").reason("INTERRUPTED").build());
        } finally {
            gatewayLatency.record(System.nanoTime() - start, java.util.concurrent.TimeUnit.NANOSECONDS);
        }
    }
}

@RestController
@RequestMapping("/api/payments")
@RequiredArgsConstructor
class PaymentController {
    private final PaymentDomainService service;

    @PostMapping
    public ResponseEntity<Map<String, Object>> authorize(@RequestBody @jakarta.validation.Valid PaymentRequest req) {
        Payment p = service.process(req.orderId(), req.customerId(), req.amount());
        boolean approved = "APPROVED".equals(p.getStatus());
        return ResponseEntity.status(approved ? HttpStatus.OK : HttpStatus.PAYMENT_REQUIRED).body(Map.of(
            "paymentId", p.getId().toString(),
            "approved", approved,
            "status", p.getStatus(),
            "reason", p.getReason() == null ? "" : p.getReason()
        ));
    }
}

record PaymentRequest(@NotNull UUID orderId, @NotBlank String customerId, @DecimalMin("0.01") BigDecimal amount) {}

@RestController
class HealthController {
    @GetMapping("/")
    public Map<String, String> root() {
        return Map.of("service", "payment-service", "status", "UP");
    }
}
