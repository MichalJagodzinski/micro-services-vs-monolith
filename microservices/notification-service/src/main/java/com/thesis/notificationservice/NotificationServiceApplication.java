package com.thesis.notificationservice;

import com.fasterxml.jackson.databind.JsonNode;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import jakarta.persistence.*;
import lombok.*;
import org.springframework.boot.SpringApplication;
import org.springframework.boot.autoconfigure.SpringBootApplication;
import org.springframework.data.jpa.repository.JpaRepository;
import org.springframework.kafka.annotation.EnableKafka;
import org.springframework.kafka.annotation.KafkaListener;
import org.springframework.transaction.annotation.Transactional;
import org.springframework.web.bind.annotation.*;

import java.time.Instant;
import java.util.Map;
import java.util.UUID;

@SpringBootApplication
@EnableKafka
public class NotificationServiceApplication {
    public static void main(String[] args) {
        SpringApplication.run(NotificationServiceApplication.class, args);
    }
}

@Entity
@Table(name = "notifications")
@Data
@NoArgsConstructor
@AllArgsConstructor
@Builder
class Notification {
    @Id
    @GeneratedValue(strategy = GenerationType.UUID)
    private UUID id;

    @Column(nullable = false)
    private String customerId;

    @Column(nullable = false, length = 30)
    private String channel;

    @Column(nullable = false, length = 50)
    private String type;

    @Column
    private UUID relatedEntityId;

    @Column(nullable = false, length = 20)
    private String status;

    @Column(nullable = false)
    private Instant createdAt;

    @PrePersist
    void onCreate() { if (createdAt == null) createdAt = Instant.now(); }
}

interface NotificationRepository extends JpaRepository<Notification, UUID> {}

@org.springframework.stereotype.Service
@RequiredArgsConstructor
@lombok.extern.slf4j.Slf4j
class NotificationDomainService {

    private final NotificationRepository repository;
    private final MeterRegistry meterRegistry;
    private Counter sentEmail;
    private Counter sentSms;
    private Timer sendTimer;

    @jakarta.annotation.PostConstruct
    void init() {
        sentEmail = Counter.builder("notification.sent").tag("channel", "EMAIL").register(meterRegistry);
        sentSms = Counter.builder("notification.sent").tag("channel", "SMS").register(meterRegistry);
        sendTimer = Timer.builder("notification.send.duration")
            .publishPercentiles(0.5, 0.95, 0.99).register(meterRegistry);
    }

    @Transactional
    public void sendEmail(String customerId, String type, UUID relatedId) {
        sendTimer.record(() -> {
            try { Thread.sleep(5 + (long)(Math.random() * 15)); }
            catch (InterruptedException ignored) { Thread.currentThread().interrupt(); }

            repository.save(Notification.builder()
                .customerId(customerId).channel("EMAIL").type(type)
                .relatedEntityId(relatedId).status("SENT").build());
        });
        sentEmail.increment();
    }
}

@org.springframework.stereotype.Component
@RequiredArgsConstructor
@lombok.extern.slf4j.Slf4j
class EventListener {

    private final NotificationDomainService service;
    private final ObjectMapper mapper = new ObjectMapper();

    @KafkaListener(topics = "orders", groupId = "notification-service")
    public void onOrderEvent(String message) {
        process(message, "orders");
    }

    @KafkaListener(topics = "documents", groupId = "notification-service")
    public void onDocumentEvent(String message) {
        process(message, "documents");
    }

    private void process(String message, String source) {
        try {
            JsonNode node = mapper.readTree(message);
            String type = node.path("type").asText();
            String customerId = node.path("customerId").asText("");
            String idField = "documents".equals(source) ? "documentId" : "orderId";
            String idStr = node.path(idField).asText(null);
            UUID id = idStr != null ? UUID.fromString(idStr) : null;

            switch (type) {
                case "OrderPaid" -> service.sendEmail(customerId, "ORDER_PAID", id);
                case "OrderFailed" -> service.sendEmail(customerId, "ORDER_FAILED", id);
                case "DocumentGenerated" -> service.sendEmail(customerId, "INVOICE_READY", id);
                default -> log.debug("Ignoring event type: {}", type);
            }
        } catch (Exception e) {
            log.error("Failed to process event from {}: {}", source, e.getMessage());
        }
    }
}

@RestController
class HealthController {
    @GetMapping("/")
    public Map<String, String> root() {
        return Map.of("service", "notification-service", "status", "UP");
    }
}
