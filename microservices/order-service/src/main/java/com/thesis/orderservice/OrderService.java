package com.thesis.orderservice;

import com.fasterxml.jackson.databind.ObjectMapper;
import io.micrometer.core.instrument.Counter;
import io.micrometer.core.instrument.MeterRegistry;
import io.micrometer.core.instrument.Timer;
import lombok.RequiredArgsConstructor;
import lombok.extern.slf4j.Slf4j;
import org.springframework.kafka.core.KafkaTemplate;
import org.springframework.stereotype.Service;
import org.springframework.transaction.annotation.Transactional;

import java.math.BigDecimal;
import java.util.Map;
import java.util.UUID;

@Service
@RequiredArgsConstructor
@Slf4j
public class OrderService {

    private final OrderRepository orderRepository;
    private final PaymentClient paymentClient;
    private final KafkaTemplate<String, String> kafka;
    private final MeterRegistry meterRegistry;
    private final ObjectMapper mapper = new ObjectMapper();

    private Counter ordersCreated;
    private Counter ordersPaid;
    private Counter ordersFailed;
    private Timer orderProcessingTimer;

    @jakarta.annotation.PostConstruct
    void init() {
        ordersCreated = Counter.builder("orders.created").register(meterRegistry);
        ordersPaid = Counter.builder("orders.paid").register(meterRegistry);
        ordersFailed = Counter.builder("orders.failed").register(meterRegistry);
        orderProcessingTimer = Timer.builder("orders.processing.duration")
            .publishPercentiles(0.5, 0.95, 0.99)
            .register(meterRegistry);
    }

    @Transactional
    public Order createOrder(String customerId, String productId, int quantity, BigDecimal unitPrice) {
        return orderProcessingTimer.record(() -> doCreate(customerId, productId, quantity, unitPrice));
    }

    private Order doCreate(String customerId, String productId, int quantity, BigDecimal unitPrice) {
        BigDecimal total = unitPrice.multiply(BigDecimal.valueOf(quantity));

        Order order = Order.builder()
            .customerId(customerId)
            .productId(productId)
            .quantity(quantity)
            .totalAmount(total)
            .status("PENDING")
            .build();
        order = orderRepository.save(order);
        ordersCreated.increment();

        // Publish "OrderCreated" event to Kafka so other services can react
        publishEvent("orders", order.getId().toString(), Map.of(
            "type", "OrderCreated",
            "orderId", order.getId().toString(),
            "customerId", customerId,
            "amount", total
        ));

        // Synchronous payment call via REST + Circuit Breaker
        boolean approved = paymentClient.authorize(order.getId(), customerId, total);

        if (approved) {
            order.setStatus("PAID");
            ordersPaid.increment();
            publishEvent("orders", order.getId().toString(), Map.of(
                "type", "OrderPaid",
                "orderId", order.getId().toString(),
                "customerId", customerId,
                "amount", total
            ));
        } else {
            order.setStatus("FAILED");
            ordersFailed.increment();
            publishEvent("orders", order.getId().toString(), Map.of(
                "type", "OrderFailed",
                "orderId", order.getId().toString(),
                "reason", "PAYMENT_DECLINED"
            ));
        }

        return orderRepository.save(order);
    }

    @Transactional(readOnly = true)
    public Order getOrder(UUID id) {
        return orderRepository.findById(id)
            .orElseThrow(() -> new RuntimeException("Order not found: " + id));
    }

    private void publishEvent(String topic, String key, Map<String, ?> payload) {
        try {
            kafka.send(topic, key, mapper.writeValueAsString(payload));
        } catch (Exception e) {
            log.error("Failed to publish event: {}", e.getMessage());
        }
    }
}
