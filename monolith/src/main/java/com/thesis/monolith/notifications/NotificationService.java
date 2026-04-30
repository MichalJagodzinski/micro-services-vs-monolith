package com.thesis.monolith.notifications;

import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class NotificationService {

    private final NotificationRepository notificationRepository;
    private final MeterRegistry meterRegistry;
    private Timer sendTimer;

    @jakarta.annotation.PostConstruct
    void init() {
        sendTimer = Timer.builder("notification.send.duration")
            .publishPercentiles(0.5, 0.95, 0.99)
            .register(meterRegistry);
    }

    @Transactional
    public void sendOrderConfirmation(String customerId, UUID orderId, BigDecimal amount) {
        sendTimer.record(() -> {
            try {
                // Simulate email API call
                Thread.sleep(5 + (long)(Math.random() * 15));
            } catch (InterruptedException ignored) {
                Thread.currentThread().interrupt();
            }

            Notification n = Notification.builder()
                .customerId(customerId)
                .channel("EMAIL")
                .type("ORDER_CONFIRMATION")
                .relatedOrderId(orderId)
                .amount(amount)
                .status("SENT")
                .build();
            notificationRepository.save(n);
        });
    }
}
